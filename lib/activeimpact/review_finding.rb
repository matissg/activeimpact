# frozen_string_literal: true

require_relative "corrective_feedback_rule"

module ActiveImpact
  class ReviewFinding
    def self.build(code, severity, location: nil, evidence: {}, evidence_basis: nil, confidence: nil)
      {code: code.to_s, severity: severity.to_s, location: location, evidence: evidence,
       evidence_basis: (evidence_basis || :rule_or_scope_assessment).to_s,
       confidence: (confidence || :medium).to_s,
       action: CorrectiveFeedbackRule::ACTIONS.fetch(code, CorrectiveFeedbackRule::ACTIONS.fetch(:analysis_warning))}
    end

    def self.location(path, line = nil, definition: nil)
      result = {path: safe_path(path)}
      result[:line] = line if line
      result[:definition] = safe_text(definition) if definition
      result
    end

    def self.safe_path(path)
      value = path.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "�")
      unsafe = value.start_with?("/", "~/", "\\") || value.match?(/\A[A-Za-z]:[\\\/]/)
      unsafe ||= value.split(/[\\\/]/).include?("..") || value.include?("\0")
      return "[path omitted]" if unsafe
      truncate(value.gsub(/[[:cntrl:]]/, "�"), 240)
    end

    def self.safe_text(value)
      truncate(value.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "�")
        .gsub(/[[:cntrl:]]/, "?"), 120)
    end

    def self.truncate(value, max_bytes)
      return value if value.bytesize <= max_bytes
      "#{value.byteslice(0, max_bytes - 3).scrub("")}…"
    end
    private_class_method :safe_path, :safe_text, :truncate
  end
  private_constant :ReviewFinding
end
