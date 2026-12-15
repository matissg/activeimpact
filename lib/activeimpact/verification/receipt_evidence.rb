# frozen_string_literal: true

require_relative "receipt"
require_relative "receipt_reader"

module ActiveImpact
  class Verification::ReceiptEvidence
    Result = Data.define(:status, :reason, :coverage, :rspec_status)

    def self.execution_status(proof)
      return :unavailable unless proof&.status == :complete
      return :incomplete if proof.dry_run || !proof.targets.all? { |target| fully_executed?(target) }
      return :passed if proof.targets.all? { |target| target.passed.positive? && target.failed.zero? }
      :not_passing
    end

    def self.fully_executed?(target)
      outcomes = target.passed + target.failed + target.pending
      target.defined_count.positive? && target.started == target.defined_count && outcomes == target.started
    end
    private_class_method :fully_executed?

    def initialize(path:, changes:, plan:, recommendation:, size:, observation:, fingerprint:)
      @path, @changes, @plan, @recommendation, @size = path, changes, plan, recommendation, size
      @observation, @fingerprint = observation, fingerprint
    end

    def assess
      return result("absent") unless @path
      @payload = Verification::ReceiptReader.read(@path)
      return result("rejected", "partial_receipt") unless complete_identity?
      return result("rejected", "stale_receipt") unless current_identity?
      return result("rejected", "unrelated_receipt") unless matching_context?
      assess_outcome
    rescue ArgumentError
      result("rejected", "malformed_receipt")
    end

    private

    def assess_outcome
      @rspec_status = @payload.dig("rspec", "status")
      return result("insufficient", "verification_skipped") if skipped_without_targets?
      return result("rejected", "receipt_not_passing") if failed_hook? || failed_before_rspec?
      execution = execution_status
      return result("insufficient", "execution_proof_unavailable") if execution == :unavailable
      return result("insufficient", "execution_proof_insufficient") if execution == :incomplete
      return passing_result if execution == :passed && passing_receipt?
      return result("rejected", "receipt_not_passing") if @rspec_status == "failed"
      result("insufficient", "execution_proof_insufficient")
    end

    def current_identity?
      identity = @payload.fetch("identity")
      @observation.complete && identity["status"] == "current" &&
        identity["start_identity_digest"] == identity["observed_identity_digest"] &&
        identity["observed_identity_digest"] == @observation.identity_digest &&
        identity["context_digest"] == @observation.context_digest &&
        identity["project_id"] == @fingerprint.project_id && identity["worktree_id"] == @fingerprint.worktree_id &&
        identity["base"] == @changes.base && identity["head"] == @changes.current_head &&
        identity["analyzer_version"] == VERSION && identity["content_digest"] == @observation.content_digest &&
        identity["inputs_digest"] == @observation.inputs_digest
    end

    def complete_identity?
      identity = @payload.fetch("identity")
      identity["complete"] && identity["start_complete"] && identity["finish_complete"] &&
        identity["unknown_count"].zero? && identity["start_identity_digest"].is_a?(String) &&
        identity["observed_identity_digest"].is_a?(String) && identity["context_digest"].is_a?(String)
    end

    def matching_context?
      target_evidence? && matching_recommendation? && matching_size?
    end

    def target_evidence?
      @payload.dig("targets", "sha256") == Verification::Receipt.target_digest(@plan.targets) &&
        @payload.dig("targets", "count") == @plan.targets.size
    end

    def matching_recommendation?
      saved = @payload.dig("scope", "recommendation")
      saved.is_a?(Hash) && saved["action"] == @recommendation[:action] &&
        saved["reason_codes"] == @recommendation[:reason_codes]
    end

    def matching_size?
      saved = @payload.fetch("size")
      saved["status"] == @size[:status] && saved["source"] == @size[:source] &&
        saved["uncertain_references"] == @size[:uncertain_references] &&
        saved["limits"] == {"method_limit" => @size[:limits][:method_limit], "type_limit" => @size[:limits][:type_limit]}
    end

    def skipped_without_targets?
      @payload["result"] == "skipped" && @rspec_status == "skipped" && @plan.targets.empty? && hooks_passed?
    end

    def passing_receipt?
      @payload["result"] == "passed" && @rspec_status == "passed" &&
        @payload.dig("rspec", "exit_status") == 0 && hooks_passed?
    end

    def execution_status
      proof = @payload.dig("rspec", "execution")
      return :unavailable unless proof && proof["complete"]
      expected = @plan.targets.map { |path| Digest::SHA256.hexdigest(path.b) }.sort_by(&:b)
      return :incomplete unless proof["files_to_run"] == expected
      self.class.execution_status(Verification::RSpecExecutionEvidence.from_validated_payload(proof))
    end

    def failed_hook?
      %w[quality preparation].any? { |name| @payload.dig("hooks", name, "status") == "failed" }
    end

    def failed_before_rspec?
      @payload["result"] == "failed" && @rspec_status == "skipped" && @plan.targets.any?
    end

    def passing_result
      return result("insufficient", "full_suite_required", "selected_targets") if @recommendation[:action] == "full_suite"
      result("accepted", nil, "selected_targets")
    end

    def hooks_passed?
      %w[quality preparation].all? do |name|
        %w[passed skipped].include?(@payload.dig("hooks", name, "status"))
      end
    end

    def result(status, reason = nil, coverage = nil)
      Result.new(status, reason, coverage, @rspec_status)
    end
  end
end
