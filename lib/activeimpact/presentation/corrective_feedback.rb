# frozen_string_literal: true

require "digest"
require "json"
require_relative "../review"
require_relative "../corrective_feedback_rules"

module ActiveImpact
  module Presentation
    class CorrectiveFeedback
      def initialize(report, verification: nil)
        @report, @verification = report, verification
        @reference = evidence_reference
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
        selected = actions.first(CorrectiveFeedbackRules::MAX_ACTIONS)
        omitted += actions.size - selected.size
        result = payload(selected, total, omitted)
        while JSON.generate(result).bytesize > CorrectiveFeedbackRules::MAX_BYTES && selected.any?
          selected.pop
          omitted += 1
          result = payload(selected, total, omitted)
        end
        result
      end

      def payload(actions, total, omitted)
        {"schema_version" => 1, "decision" => actions.first&.fetch("decision", "information") || "information",
         "total_actions" => total, "omitted_count" => omitted, "max_bytes" => CorrectiveFeedbackRules::MAX_BYTES,
         "actions" => actions, "local_evidence_reference" => @reference}
      end

      def finding_actions
        rows = Array(field(@report, :findings))
        actions = rows.filter_map { |finding| finding_action(finding) }
        [actions, rows.size - actions.size]
      end

      def finding_action(finding)
        return unless finding.is_a?(Hash)
        code = field(finding, :code).to_s
        severity = field(finding, :severity).to_s
        return unless CorrectiveFeedbackRules::ACTION_CODES.include?(code) &&
          ::ActiveImpact::Review::SEVERITIES.include?(severity)
        action(code, severity, field(finding, :location), ::ActiveImpact::Review::ACTIONS.fetch(code.to_sym),
          CorrectiveFeedbackRules::NEXT_CHECKS.fetch(code))
      end

      def verification_action
        return review_verification_action unless @verification
        return if %w[satisfied review_required].include?(field(@verification, :status))
        code = verification_code
        action(code, "error", nil, CorrectiveFeedbackRules::INSTRUCTIONS.fetch(code), verification_check(code))
      end

      def review_verification_action
        count = field(@report, :changed_count)
        return unless count.instance_of?(Integer) && count.positive?
        return if field(field(@report, :verification), :executed)
        recommendation = field(field(@report, :recommendation), :action).to_s
        code = %w[selected_targets full_suite].include?(recommendation) ? "missing_verification" : "manual_review"
        severity = (code == "manual_review") ? "advisory" : "error"
        action(code, severity, nil, CorrectiveFeedbackRules::INSTRUCTIONS[code],
          recommendation_check(recommendation))
      end

      def verification_code
        reasons = Array(field(@verification, :reason_codes)).map(&:to_s)
        return "conflicting_evidence" if reasons.include?("conflicting_evidence")
        return "verification_failed" if (reasons & %w[receipt_not_passing failed_full_suite]).any?
        "missing_verification"
      end

      def verification_check(_code)
        next_action = field(@verification, :next_safe_action).to_s
        return CorrectiveFeedbackRules::VERIFICATION_CHECKS.fetch(next_action) if
          CorrectiveFeedbackRules::VERIFICATION_CHECKS.key?(next_action)
        recommendation_check(field(field(@report, :recommendation), :action).to_s)
      end

      def recommendation_check(action)
        {"full_suite" => "run_full_suite", "selected_targets" => "run_selected_targets",
         "manual_review" => "review_changed_paths"}.fetch(action, "run_required_verification")
      end

      def action(code, severity, location, instruction, next_check)
        location = safe_location(location)
        identifier = Digest::SHA256.hexdigest(JSON.generate([code, location, @reference]))[0, 16]
        {"id" => "ai-#{code}-#{identifier}", "reason" => code, "decision" => decision(severity),
         "severity" => severity, "location" => location, "instruction" => instruction,
         "next_check" => next_check, "evidence_reference" => @reference["observed_identity_digest"]}
      end

      def decision(severity)
        {"error" => "block", "advisory" => "review", "info" => "information"}.fetch(severity)
      end

      def sort_key(action)
        location = action["location"] || {}
        [CorrectiveFeedbackRules::PRIORITY.fetch(action["reason"],
          10 + ::ActiveImpact::Review::SEVERITIES.index(action["severity"])),
          location["path"].to_s, location["line"] || 0, action["reason"], action["id"]]
      end

      def safe_location(location)
        return unless location.is_a?(Hash) && field(location, :path).is_a?(String)
        path, truncated = safe_path(field(location, :path))
        result = {"path" => path, "truncated" => truncated}
        line = field(location, :line)
        result["line"] = line if line.instance_of?(Integer) && line.positive?
        result
      end

      def safe_path(path)
        value = path.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "�")
        unsafe = value.start_with?("/", "~", "\\") || value.match?(/\A[A-Za-z]:[\\\/]/)
        unsafe ||= value.include?("\0") || value.split(/[\\\/]/).include?("..")
        return ["[path omitted]", false] if unsafe
        value = value.gsub(/[[:cntrl:]]/, "�")
        return [value, false] if value.bytesize <= CorrectiveFeedbackRules::MAX_PATH_BYTES
        [value.byteslice(0, CorrectiveFeedbackRules::MAX_PATH_BYTES).scrub(""), true]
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
    end
  end
end
