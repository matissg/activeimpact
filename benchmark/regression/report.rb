# frozen_string_literal: true

require_relative "metric_summary"

module ActiveImpactRegression
  class Report
    def initialize(results, seed)
      @results = results
      @seed = seed
    end

    def to_h
      {schema_version: 1, seed: @seed, offline: true, cases: case_rows}
        .merge(MetricSummary.new(@results).to_h)
    end

    private

    def case_rows
      @results.map do |result|
        scenario = result.fetch(:scenario)
        {name: scenario.fetch("name"), calibration: result.fetch(:calibration),
         risk: scenario.fetch("risk"), action: result.dig(:plan, "recommendation", "action"),
         expected_action: scenario.fetch("expected_action"),
         selected_targets: selected_targets(result), eligible_specs: result.dig(:plan, "eligible_spec_count"),
         expected_failures: scenario.fetch("expected_failures"),
         selected_failures: result.dig(:selected, :failures), full_failures: result.dig(:full, :failures),
         selected_mode: result.dig(:selected, :mode).to_s, false_positive_specs: false_positive_specs(result),
         unmapped: result.dig(:plan, "unmapped"), unsupported: result.dig(:plan, "unsupported")}
      end.sort_by { |row| [row[:name], row[:calibration].to_s] }
    end

    def selected_targets(result)
      return [] if result.fetch(:calibration)
      result.dig(:plan, "targets") || []
    end

    def false_positive_specs(result)
      selected_targets(result) - result.dig(:scenario, "relevant_specs")
    end
  end
end
