# frozen_string_literal: true

require "json"
require "digest"
require_relative "worktree_fingerprint"
require_relative "host_evidence"
require_relative "receipt_evidence"

module ActiveImpact
  class Verification::Evidence
    def initialize(changes:, plan:, scope:, size:, fingerprint_policy:, impact: false, receipt_path: nil,
      trusted_host_adapter: nil, hooks: {}, coverage: false, recommendation: nil, ci_report_path: nil)
      @changes, @plan, @scope, @size = changes, plan, scope, size
      @receipt_path, @host_adapter = receipt_path, trusted_host_adapter
      @ci_report_path = ci_report_path
      @fingerprint_policy = fingerprint_policy
      @recommendation = recommendation || plan.recommendation(scope.to_h)
      @fingerprint = Verification::WorktreeFingerprint.new(changes, targets: plan.targets,
        options: {coverage: coverage, impact: impact}, policy: fingerprint_policy, hooks: hooks)
      @observation = @fingerprint.capture
    end

    def to_h
      @reported_ci = ci_report_assessment
      return report("rejected", "size_policy_failed", empty_receipt, {status: "absent"}) if @size[:status] == "failed"
      return report("rejected", "inputs_unknown", empty_receipt, {status: "absent"}) unless @observation.complete
      local = receipt_assessment
      host = host_assessment
      return report("rejected", "conflicting_evidence", local, host) if conflict?(local, host)
      return report("rejected", "stale_worktree", local, host) unless worktree_current?
      decide(local, host)
    end

    def exit_status(result)
      {"satisfied" => 0, "missing" => 2, "review_required" => 2, "rejected" => 3}.fetch(result.fetch(:status))
    end

    private

    def ci_report_assessment
      return {status: "absent", reported: false, matched: false, authenticated: false} unless @ci_report_path
      require_relative "ci_report"
      request = {base: @changes.base, head: @observation.head, tested_commit: @observation.head,
                 inputs_digest: @observation.inputs_digest, content_digest: @observation.content_digest,
                 analyzer_version: VERSION, repository_digest: @changes.repository_digest,
                 policy_digest: Digest::SHA256.hexdigest(JSON.generate(@size.slice(:path, :source_digest, :limits))),
                 eligible_spec_count: @plan.eligible_spec_count}
      Verification::CiReport.new(path: @ci_report_path, request: request).to_h
    end

    def receipt_assessment
      Verification::ReceiptEvidence.new(path: @receipt_path, changes: @changes, plan: @plan,
        recommendation: @recommendation, size: @size, observation: @observation,
        fingerprint: @fingerprint).assess
    end

    def empty_receipt
      Verification::ReceiptEvidence::Result.new("absent", nil, nil, nil)
    end

    def worktree_current?
      current = @fingerprint.capture
      current.complete && current.head == @observation.head &&
        current.inputs_digest == @observation.inputs_digest && current.content_digest == @observation.content_digest &&
        current.context_digest == @observation.context_digest && current.identity_digest == @observation.identity_digest
    end

    def host_assessment
      return {status: "absent"} unless @host_adapter
      return {status: "rejected", reason: "untrusted_adapter_type"} unless @host_adapter.is_a?(Verification::TrustedHostAdapter)
      assess_host_response(@host_adapter.evidence_for(host_request))
    rescue
      {status: "rejected", reason: "host_adapter_failed"}
    end

    def host_request
      Verification::HostRequest.new(@changes.base, @observation.head, @observation.inputs_digest, @observation.content_digest,
        VERSION, "full", @plan.eligible_spec_count, Verification::Receipt.target_digest(@plan.targets), @plan.targets.size)
    end

    def assess_host_response(evidence)
      return {status: "rejected", reason: "malformed_host_evidence"} unless valid_host_evidence?(evidence)
      return {status: "rejected", reason: "unrelated_host_evidence"} unless matching_host_inputs?(evidence)
      {status: (evidence.status == "passed") ? "accepted" : "failed", suite: evidence.suite}
    end

    def valid_host_evidence?(evidence)
      evidence.is_a?(Verification::HostEvidence) && evidence.complete == true && evidence.suite == "full" &&
        %w[passed failed].include?(evidence.status)
    end

    def matching_host_inputs?(evidence)
      evidence.base == @changes.base && evidence.head == @observation.head &&
        evidence.inputs_digest == @observation.inputs_digest && evidence.content_digest == @observation.content_digest &&
        evidence.analyzer_version == VERSION && evidence.eligible_spec_count == @plan.eligible_spec_count
    end

    def conflict?(local, host)
      local.status == "accepted" && host[:status] == "failed" ||
        local.reason == "receipt_not_passing" && host[:status] == "accepted"
    end

    def decide(local, host)
      return report("rejected", local.reason, local, host) if local.status == "rejected"
      return report("rejected", host[:reason], local, host) if host[:status] == "rejected"
      coverage = verified_coverage(local, host)
      reason = review_reason(coverage)
      status = if reason
        "review_required"
      else
        coverage ? "satisfied" : "missing"
      end
      report(status, reason || (coverage ? nil : next_reason(local, host)), local, host, coverage)
    end

    def verified_coverage(local, host)
      return "full_suite" if host[:status] == "accepted"
      local.coverage if local.status == "accepted"
    end

    def review_reason(coverage)
      return "unmapped_sources" if @plan.unmapped.any?
      return "unsupported_paths" if @plan.unsupported.any? &&
        @recommendation[:action] == "selected_targets" && coverage != "full_suite"
      return "scope_limitations" if @scope.to_h[:limitations].any?
      return "analysis_incomplete" if @recommendation[:reason_codes].include?("analysis_incomplete")
      "manual_review" if @recommendation[:action] == "manual_review"
    end

    def next_reason(local, host)
      return "failed_full_suite" if host[:status] == "failed"
      return "full_suite_required" if @recommendation[:action] == "full_suite"
      return "unsupported_paths" if @plan.unsupported.any?
      return local.reason if local.status == "insufficient"
      "verification_missing"
    end

    def report(status, reason, local, host, coverage = nil)
      {schema_version: 1, status: status, recommendation: @recommendation,
       targets: {sha256: Verification::Receipt.target_digest(@plan.targets), count: @plan.targets.size},
       size: @size.slice(:status, :source, :limits, :uncertain_references),
       eligible_spec_count: @plan.eligible_spec_count, coverage: coverage,
       provenance: ci_provenance,
       unmapped: @plan.unmapped, unsupported: @plan.unsupported, unassessed_paths: @plan.unassessed_paths,
       scope: @scope.to_h,
       evidence: {receipt: local.to_h, ci_report: @reported_ci, trusted_host: host}, reason_codes: [reason].compact,
       next_safe_action: next_action(status, reason, coverage, host)}
    end

    def ci_provenance
      {base: @changes.base, head: @observation.head, tested_commit: @observation.head,
       inputs_digest: @observation.inputs_digest, content_digest: @observation.content_digest,
       analyzer_version: VERSION, repository_digest: @changes.repository_digest,
       policy_digest: Digest::SHA256.hexdigest(JSON.generate(@size.slice(:path, :source_digest, :limits))),
       eligible_spec_count: @plan.eligible_spec_count}
    end

    def next_action(status, reason, coverage, host)
      return "none" if status == "satisfied"
      return "resolve_conflicting_evidence" if reason == "conflicting_evidence"
      return "investigate_failed_verification" if reason == "receipt_not_passing"
      return "regenerate_evidence_for_current_inputs" if status == "rejected"
      return "investigate_failed_full_suite" if host[:status] == "failed"
      return "run_full_suite" if @recommendation[:action] == "full_suite" && coverage.nil?
      return "review_unmapped_sources" if reason == "unmapped_sources"
      return "review_unsupported_paths" if reason == "unsupported_paths"
      return "review_scope_limitations" if reason == "analysis_incomplete"
      return "review_scope_limitations" if reason == "scope_limitations"
      return "review_changes_and_choose_tests" if reason == "manual_review"
      return "run_full_suite" if reason == "full_suite_required"
      return "run_selected_targets" if reason == "verification_missing"
      "review_verification_result"
    end
  end
end
