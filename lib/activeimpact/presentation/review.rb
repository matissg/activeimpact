# frozen_string_literal: true

require "json"
require_relative "summary"

module ActiveImpact
  module Presentation
    class Review
      FINDING_LIMIT = 5

      def initialize(report)
        @report = report
      end

      def render(summary: false)
        payload = summary ? summarized : @report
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
