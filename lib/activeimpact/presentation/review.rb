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
        @report.merge(findings: Summary.rows(findings, limit: FINDING_LIMIT))
      end
    end
  end
end
