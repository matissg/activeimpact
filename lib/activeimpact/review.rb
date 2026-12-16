# frozen_string_literal: true

require_relative "audit"
require_relative "corrective_feedback_rule"
require_relative "review_finding"
require_relative "review_analysis_findings"
require_relative "size_check"
require_relative "verification/scope"
require_relative "verification/spec_plan"
require_relative "verification/worktree_fingerprint"

module ActiveImpact
  class Review
    EXIT_CODES = {clean: 0, review_required: 2, policy_failure: 3, analysis_failure: 4}.freeze
    attr_reader :plan, :scope, :recommendation

    def self.failure(changes: nil)
      finding = ReviewFinding.build(:analysis_failure, :error, evidence: {})
      {schema_version: 1, command: "review", base: changes&.base, head: head(changes), complete: false,
       result: "analysis_failure", exit_code: EXIT_CODES.fetch(:analysis_failure), policy: nil,
       comparison: {available: false, reason: "analysis_failure"},
       worktree: {schema_version: Verification::WorktreeFingerprint::SCHEMA_VERSION,
                  status: "unknown", complete: false, identity_digest: nil},
       verification: {executed: false, selected_targets: nil, eligible_spec_count: nil},
       finding_summary: summarize([finding]), findings: [finding]}
    end

    def self.head(changes)
      changes&.head
    rescue
      nil
    end

    def self.summarize(findings)
      counts = CorrectiveFeedbackRule::SEVERITIES.to_h do |severity|
        [severity.to_s, findings.count { |finding| finding[:severity] == severity.to_s }]
      end
      {total: findings.size,
       highest_severity: CorrectiveFeedbackRule::SEVERITIES.find { |severity| counts.fetch(severity.to_s).positive? }&.to_s || "none",
       by_severity: counts}
    end

    def initialize(changes, policy:, limits:, policy_source:, fingerprint:, starting_observation:, previous_limits: limits)
      @changes, @policy, @limits, @policy_source = changes, policy, limits, policy_source
      @fingerprint, @starting_observation = fingerprint, starting_observation
      @layout = changes.layout
      size_paths = changes.files.keys.select { |path| @layout.source?(path) }
      @index = Audit::Index.new(changes.root, definition_paths: size_paths, layout: @layout)
      @impact = Audit.impact(changes, index: @index, layout: @layout)
      @size_check = SizeCheck.new(changes, **limits, previous_limits: previous_limits, index: @index)
      @plan = Verification::SpecPlan.new(root: changes.root, paths: changes.paths,
        affected: @impact[:affected], predecessors: @impact[:predecessors], layout: @layout)
      @scope = Verification::Scope.new(root: changes.root, paths: changes.paths,
        previous_paths: changes.previous_paths, previous_options: changes.previous_rspec_options,
        layout: @layout, targets: @plan.targets)
      @recommendation = @plan.recommendation(@scope.to_h, analysis_complete: @impact[:complete])
    end

    def to_h
      worktree = @fingerprint.evidence_since(@starting_observation)
      findings = all_findings(incomplete: !@impact[:complete] || worktree[:status] != "current")
      complete = @impact[:complete] && worktree[:status] == "current"
      report(findings, complete, result_for(findings, complete, worktree[:status]), worktree)
    end

    private

    def report(findings, complete, result, worktree)
      {schema_version: 1, command: "review", base: @changes.base, head: worktree[:head],
       complete: complete, result: result.to_s, exit_code: EXIT_CODES.fetch(result),
       worktree: worktree,
       layout: @layout.to_h,
       changed_count: @changes.paths.size, recommendation: @recommendation,
       policy: @limits.merge(source: @policy_source, uncertain_references: @policy.uncertain_references),
       comparison: {available: true, basis: "changed_definition_sizes", base: @changes.base, head: worktree[:head]},
       scope: @scope.to_h.merge(unmapped: @plan.unmapped, unsupported: @plan.unsupported,
         unassessed_paths: @plan.unassessed_paths),
       verification: {executed: false, selected_targets: @plan.targets.size, eligible_spec_count: @plan.eligible_spec_count},
       finding_summary: self.class.summarize(findings), findings: findings}
    end

    def all_findings(incomplete: !@impact[:complete])
      findings = size_findings + ReviewAnalysisFindings.new(index: @index, changes: @changes,
        plan: @plan, impact: @impact).to_a
      findings << ReviewFinding.build(:analysis_incomplete, :advisory, evidence_basis: :inventory_gap, confidence: :low) if incomplete && findings.none? { |row| row[:code] == "analysis_incomplete" }
      findings.sort_by { |row| sort_key(row) }
    end

    def size_findings
      @size_check.findings.map do |size|
        severity = if size[:code] == :size_growth
          :error
        elsif size[:change_status] == :ambiguous_baseline
          :advisory
        else
          :info
        end
        location = ReviewFinding.location(size[:path], size[:line], definition: size[:name])
        evidence = size.slice(:kind, :previous_size, :current_size, :signed_change, :previous_limit,
          :limit, :allowed, :previous_excess, :existing_debt, :required_reduction, :change_status)
        ReviewFinding.build(size[:code], severity, location: location, evidence: evidence,
          evidence_basis: size[:previous_size] ? :measured_definition_delta : :measured_definition_size,
          confidence: (size[:change_status] == :ambiguous_baseline) ? :low : :high)
      end
    end

    def sort_key(row)
      location = row[:location] || {}
      severity = CorrectiveFeedbackRule::SEVERITY_CODES.fetch(row[:severity])
      [CorrectiveFeedbackRule::SEVERITIES.index(severity), location[:path].to_s,
        location[:line] || 0, row[:code]]
    end

    def result_for(findings, complete, worktree_status)
      return :review_required unless worktree_status == "current"
      return :policy_failure if findings.any? { |row| row[:code] == "size_growth" }
      return :review_required if !complete || findings.any? { |row| row[:severity] == "advisory" }
      :clean
    end
    private_constant :EXIT_CODES
  end
end
