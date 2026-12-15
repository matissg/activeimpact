# frozen_string_literal: true

require "json"

module ActiveImpact
  module Presentation
    class Evidence
      def initialize(report)
        @report = report
      end

      def render(json: false)
        return JSON.generate(@report) if json
        ["Verification evidence: #{@report[:status]}",
          "Recommendation: #{@report.dig(:recommendation, :action)} (#{@report.dig(:recommendation, :reason_codes).join(", ")})",
          evidence_summary,
          ci_report_summary,
          "Coverage: #{@report[:coverage] || "none"}", "Unmapped sources: #{@report[:unmapped].join(", ")}",
          "Unsupported paths: #{@report[:unsupported].join(", ")}",
          "Next safe action: #{@report[:next_safe_action]}"].join("\n")
      end

      private

      def evidence_summary
        receipt = @report.dig(:evidence, :receipt)
        "Evidence: receipt #{receipt[:status]} (#{receipt[:reason] || "none"}); host #{@report.dig(:evidence, :trusted_host, :status)}"
      end

      def ci_report_summary
        report = @report.dig(:evidence, :ci_report)
        return "Imported CI report: not supplied" if report[:status] == "absent"
        checks = report[:checks]
        return "Imported CI report: #{report[:status]} (unauthenticated)" unless checks
        "Imported CI report: #{report[:status]}, #{checks[:observed]}/#{checks[:expected]} checks; " \
          "#{report[:observed_shards]}/#{report[:expected_shards]} shards; unauthenticated"
      end
    end
  end
end
