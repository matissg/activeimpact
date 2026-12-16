# frozen_string_literal: true

require "json"
require_relative "corrective_feedback"
require_relative "summary"

module ActiveImpact
  module Presentation
    class Review
      FINDING_LIMIT = 5
      private_constant :FINDING_LIMIT

      def initialize(report, verification: nil)
        @report, @verification = report, verification
      end

      def render(summary: false)
        payload = summary ? summarized : @report
        payload = payload.merge(corrective_feedback: CorrectiveFeedback.new(@report, verification: @verification).to_h)
        JSON.generate(Summary.bounded_strings(payload))
      end

      private

      def summarized
        findings = @report.fetch(:findings)
        bounded = Summary.rows(findings, limit: FINDING_LIMIT)
        bounded[:examples] = summary_findings(findings)
        @report.merge(findings: bounded,
          summary_hint: "Omit --summary for full local findings and use activeimpact inspect PATH for file evidence.")
      end

      def summary_findings(findings)
        return findings if findings.size <= FINDING_LIMIT
        protected = [findings.find { |finding| finding[:severity] == "error" },
          findings.find { |finding| %w[analysis_incomplete unmapped_source].include?(finding[:code]) }].compact.uniq
        (protected + findings.reject { |finding| protected.include?(finding) }).first(FINDING_LIMIT)
      end
    end
  end
end
