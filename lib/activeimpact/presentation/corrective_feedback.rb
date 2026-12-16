# frozen_string_literal: true

require "digest"
require "json"
require_relative "../review"
require_relative "../corrective_feedback_rule"
require_relative "corrective_feedback_evidence"

module ActiveImpact
  module Presentation
    class CorrectiveFeedback
      def initialize(report, verification: nil)
        @report, @verification = report, verification
        @reference = evidence_reference
        @evidence = CorrectiveFeedbackEvidence.new(field_reader: method(:field), location_filter: method(:safe_location))
      end

      def to_h
        actions, unknown = finding_actions
        verification = verification_action
        actions << verification if verification
        actions.sort_by! { |item| sort_key(item) }
        feedback(actions, actions.size + unknown, unknown)
      end

      private

      def feedback(actions, total, omitted)
        selected = actions.first(CorrectiveFeedbackRule::MAX_ACTIONS)
        omitted += actions.size - selected.size
        result = payload(selected, total, omitted)
        while JSON.generate(result).bytesize > CorrectiveFeedbackRule::MAX_BYTES && selected.any?
          selected.pop
          omitted += 1
          result = payload(selected, total, omitted)
        end
        result
      end

      def payload(actions, total, omitted)
        {"schema_version" => 1, "decision" => actions.first&.fetch(:decision, :information)&.to_s || "information",
         "total_actions" => total, "omitted_count" => omitted, "max_bytes" => CorrectiveFeedbackRule::MAX_BYTES,
         "actions" => actions.map { |action| wire_action(action) }, "local_evidence_reference" => @reference}
      end

      def finding_actions
        rows = Array(field(@report, :findings))
        actions = rows.filter_map { |finding| finding_action(finding) }
        [actions, rows.size - actions.size]
      end

      def finding_action(finding)
        return unless finding.is_a?(Hash)
        code = CorrectiveFeedbackRule::ACTION_CODES[field(finding, :code).to_s]
        severity = CorrectiveFeedbackRule::SEVERITY_CODES[field(finding, :severity).to_s]
        return unless code && CorrectiveFeedbackRule::FINDING_CODES.include?(code) && severity
        evidence = field(finding, :evidence) || {}
        instruction = @evidence.instruction(code, evidence) || CorrectiveFeedbackRule::ACTIONS.fetch(code)
        action(code, severity, field(finding, :location), instruction,
          CorrectiveFeedbackRule::NEXT_CHECKS.fetch(code), evidence: @evidence.for(code, evidence),
          evidence_basis: @evidence.basis(field(finding, :evidence_basis)) || "rule_or_scope_assessment",
          confidence: @evidence.confidence(field(finding, :confidence)) || "medium")
      end

      def verification_action
        return review_verification_action unless @verification
        return if %w[satisfied review_required].include?(field(@verification, :status))
        code = verification_code
        action(code, :error, nil, CorrectiveFeedbackRule::ACTIONS.fetch(code), verification_check)
      end

      def review_verification_action
        count = field(@report, :changed_count)
        return unless count.instance_of?(Integer) && count.positive?
        return if field(field(@report, :verification), :executed)
        recommendation = field(field(@report, :recommendation), :action).to_s
        code = %w[selected_targets full_suite].include?(recommendation) ? :missing_verification : :manual_review
        severity = (code == :manual_review) ? :advisory : :error
        action(code, severity, nil, CorrectiveFeedbackRule::ACTIONS.fetch(code), recommendation_check(recommendation))
      end

      def verification_code
        reasons = Array(field(@verification, :reason_codes)).filter_map do |reason|
          CorrectiveFeedbackRule::SAFE_ACTION_CODES[reason.to_s]
        end
        return :conflicting_evidence if reasons.include?(:conflicting_evidence)
        return :verification_failed if reasons.include?(:verification_failed)
        :missing_verification
      end

      def verification_check
        next_action = CorrectiveFeedbackRule::CHECK_CODES[field(@verification, :next_safe_action).to_s]
        return next_action if CorrectiveFeedbackRule::VERIFICATION_CHECKS.include?(next_action)
        recommendation_check(field(field(@report, :recommendation), :action).to_s)
      end

      def recommendation_check(action)
        CorrectiveFeedbackRule::RECOMMENDATION_CHECKS.fetch(action, :run_required_verification)
      end

      def action(code, severity, location, instruction, next_check, evidence: {}, evidence_basis: "rule_or_scope_assessment", confidence: "medium")
        location = safe_location(location)
        identifier = Digest::SHA256.hexdigest(JSON.generate([code.to_s, wire_location(location), @reference]))[0, 16]
        {id: "ai-#{code}-#{identifier}", reason: code, decision: decision(severity),
         severity: severity, location: location, instruction: instruction,
         next_check: next_check, evidence_basis: evidence_basis, confidence: confidence,
         evidence: evidence, evidence_reference: @reference["observed_identity_digest"]}
      end

      def decision(severity)
        CorrectiveFeedbackRule::DECISIONS.fetch(severity)
      end

      def sort_key(action)
        location = action[:location] || {}
        [CorrectiveFeedbackRule::PRIORITY.fetch(action[:reason], 10 + CorrectiveFeedbackRule::SEVERITIES.index(action[:severity])),
          location[:path].to_s, location[:line] || 0, action[:reason].to_s, action[:id]]
      end

      def safe_location(location)
        return unless location.is_a?(Hash) && field(location, :path).is_a?(String)
        path, truncated = safe_path(field(location, :path))
        result = {path: path, truncated: truncated}
        line = field(location, :line)
        result[:line] = line if line.instance_of?(Integer) && line.positive?
        result
      end

      def safe_path(path)
        value = path.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "�")
        unsafe = value.start_with?("/", "~", "\\") || value.match?(/\A[A-Za-z]:[\\\/]/)
        unsafe ||= value.include?("\0") || value.split(/[\\\/]/).include?("..")
        return ["[path omitted]", false] if unsafe
        value = value.gsub(/[[:cntrl:]]/, "�")
        return [value, false] if value.bytesize <= CorrectiveFeedbackRule::MAX_PATH_BYTES
        [value.byteslice(0, CorrectiveFeedbackRule::MAX_PATH_BYTES).scrub(""), true]
      end

      def evidence_reference
        worktree = field(@report, :worktree) || {}
        targets = field(@verification, :targets) || {}
        {"kind" => "activeimpact_worktree", "schema_version" => 1,
         "status" => %w[current stale unknown].include?(field(worktree, :status)) ? field(worktree, :status) : "unknown",
         "base" => revision(field(@report, :base)), "head" => revision(field(@report, :head)),
         "start_identity_digest" => digest(field(worktree, :start_identity_digest)),
         "observed_identity_digest" => digest(field(worktree, :observed_identity_digest)),
         "content_digest" => digest(field(worktree, :content_digest)),
         "inputs_digest" => digest(field(worktree, :inputs_digest)),
         "context_digest" => digest(field(worktree, :context_digest)),
         "target_digest" => digest(field(targets, :sha256))}
      end

      def revision(value)
        value if value.is_a?(String) && value.match?(/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/)
      end

      def digest(value)
        value if value.is_a?(String) && value.match?(/\A[0-9a-f]{64}\z/)
      end

      def field(hash, key)
        hash.is_a?(Hash) ? hash.fetch(key) { hash.fetch(key.to_s, nil) } : nil
      end

      def wire_action(action)
        {"id" => action[:id], "reason" => action[:reason].to_s, "decision" => action[:decision].to_s,
         "severity" => action[:severity].to_s, "location" => wire_location(action[:location]),
         "instruction" => action[:instruction], "next_check" => action[:next_check].to_s,
         "evidence_basis" => action[:evidence_basis].to_s, "confidence" => action[:confidence].to_s,
         "evidence" => action[:evidence],
         "evidence_reference" => action[:evidence_reference]}
      end

      def wire_location(location)
        return unless location
        {"path" => location[:path], "truncated" => location[:truncated]}.tap do |result|
          result["line"] = location[:line] if location.key?(:line)
        end
      end
    end
  end
end
