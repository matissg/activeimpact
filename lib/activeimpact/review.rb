# frozen_string_literal: true

require_relative "audit"
require_relative "corrective_feedback_rule"
require_relative "size_check"
require_relative "verification/scope"
require_relative "verification/spec_plan"
require_relative "verification/worktree_fingerprint"

module ActiveImpact
  class Review
    EXIT_CODES = {clean: 0, review_required: 2, policy_failure: 3, analysis_failure: 4}.freeze
    attr_reader :plan, :scope, :recommendation

    def self.failure(changes: nil)
      finding = {code: "analysis_failure", severity: "error", location: nil, evidence: {},
                 action: CorrectiveFeedbackRule::ACTIONS.fetch(:analysis_failure)}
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

    def initialize(changes, policy:, limits:, policy_source:, fingerprint:, starting_observation:)
      @changes, @policy, @limits, @policy_source = changes, policy, limits, policy_source
      @fingerprint, @starting_observation = fingerprint, starting_observation
      size_paths = changes.files.keys.grep(/\A(?:app|lib)\/.*\.rb\z/)
      @index = Audit::Index.new(changes.root, definition_paths: size_paths)
      @impact = Audit.impact(changes, index: @index)
      @size_check = SizeCheck.new(changes, **limits, index: @index)
      @plan = Verification::SpecPlan.new(root: changes.root, paths: changes.paths,
        affected: @impact[:affected], predecessors: @impact[:predecessors])
      @scope = Verification::Scope.new(root: changes.root, paths: changes.paths,
        previous_paths: changes.previous_paths, previous_options: changes.previous_rspec_options)
      @recommendation = @plan.recommendation(@scope.to_h)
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
       changed_count: @changes.paths.size, recommendation: @recommendation,
       policy: policy_details,
       comparison: {available: true, basis: "changed_definition_sizes", base: @changes.base, head: worktree[:head]},
       verification: {executed: false, selected_targets: @plan.targets.size, eligible_spec_count: @plan.eligible_spec_count},
       finding_summary: self.class.summarize(findings), findings: findings}
    end

    def policy_details
      @limits.merge(source: @policy_source, uncertain_references: @policy.uncertain_references)
    end

    def all_findings(incomplete: !@impact[:complete])
      findings = size_findings + duplicate_findings + dynamic_findings + warning_findings + unmapped_findings
      findings << finding(:analysis_incomplete, :advisory) if incomplete && findings.none? { |row| row[:code] == "analysis_incomplete" }
      findings.uniq { |row| [row[:code], row[:location]] }.sort_by { |row| sort_key(row) }
    end

    def size_findings
      @size_check.findings.map do |size|
        severity = (size[:code] == :size_growth) ? :error : :info
        location = location(size[:path], size[:line], definition: size[:name])
        evidence = size.slice(:kind, :lines, :limit, :allowed)
        finding(size[:code], severity, location: location, evidence: evidence)
      end
    end

    def duplicate_findings
      @index.duplicates.filter_map do |group|
        locations = group.filter_map { |value| duplicate_location(value) }.uniq.sort_by { |row| [row[:path], row[:line]] }
        next if locations.size < 2
        changed_location = locations.find { |row| @changes.files.key?(row[:path]) }
        next unless changed_location
        finding(:duplicate_method_body, :advisory, location: changed_location, evidence: {locations: locations})
      end
    end

    def dynamic_findings
      @index.references.flat_map do |path, references|
        next [] unless @changes.files.key?(path)
        references.filter_map do |reference|
          finding(:dynamic_reference, :advisory, location: location(path, reference.line)) if reference.kind == :dynamic
        end
      end
    end

    def warning_findings
      @impact[:warning_details].filter_map do |warning|
        next unless @changes.files.key?(warning[:path])
        code = warning_code(warning[:kind])
        finding(code, :advisory, location: location(warning[:path], warning[:line]))
      end
    end

    def warning_code(kind)
      case kind
      when :dynamic_reference, :unresolved_dynamic_reference, :unresolved_constant then :dynamic_reference
      when :parse_failure, :read_failure, :baseline_parse, :unsupported_template then :analysis_incomplete
      else :analysis_warning
      end
    end

    def unmapped_findings
      @plan.unmapped.map do |path|
        finding(:unmapped_source, :advisory, location: location(path))
      end
    end

    def duplicate_location(value)
      path, separator, line = value.rpartition(":")
      return unless separator == ":" && line.match?(/\A\d+\z/)
      location(path, Integer(line))
    end

    def location(path, line = nil, definition: nil)
      result = {path: safe_path(path)}
      result[:line] = line if line
      result[:definition] = safe_text(definition) if definition
      result
    end

    def safe_path(path)
      value = path.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "�")
      unsafe = value.start_with?("/", "~/", "\\") || value.match?(/\A[A-Za-z]:[\\\/]/)
      unsafe ||= value.split(/[\\\/]/).include?("..") || value.include?("\0")
      return "[path omitted]" if unsafe
      value.gsub(/[[:cntrl:]]/, "�")[0, 240]
    end

    def safe_text(value)
      value.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "�")
        .gsub(/[[:cntrl:]]/, "?")[0, 120]
    end

    def finding(code, severity, location: nil, evidence: {})
      {code: code.to_s, severity: severity.to_s, location: location, evidence: evidence,
       action: CorrectiveFeedbackRule::ACTIONS.fetch(code, CorrectiveFeedbackRule::ACTIONS.fetch(:analysis_warning))}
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
