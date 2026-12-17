# frozen_string_literal: true

module ActiveImpactRegression
  class MetricSummary
    def initialize(results)
      @results = results
    end

    def to_h
      summary = {metrics: metrics, calibration: calibration, promotion_gate: promotion_gate}
      validate_calibration!(summary.fetch(:calibration))
      summary
    end

    private

    def metrics
      normal = normal_results
      counts = failure_counts(normal)
      selected_count = normal.sum { |result| selected_targets(result).size }
      eligible_count = normal.sum { |result| result.dig(:plan, "eligible_spec_count") }
      full_count = normal.count { |result| result.dig(:plan, "recommendation", "action") == "full_suite" }
      {failures: counts, failure_outcomes: failure_outcomes(normal),
       case_outcomes: case_outcomes(normal), selected_failure_recall: ratio_summary(counts[:caught], counts[:total]),
       safe_failure_recall: ratio_summary(counts[:caught] + counts[:escalated] + counts[:manual], counts[:total]),
       selection_share: ratio_summary(selected_count, eligible_count),
       full_suite_escalations: {numerator: full_count, denominator: normal.size, rate: ratio(full_count, normal.size)},
       false_positive_specs: false_positive_count(normal), unknowns: unknown_counts(normal),
       unexplained_misses: missed_failures(normal), skipped_cases: case_outcomes(normal).fetch("skipped"),
       invalid_runs: case_outcomes(normal).fetch("invalid")}
    end

    def failure_counts(results)
      outcomes = results.flat_map { |result| outcomes_for(result) }
      {caught: outcomes.count { |item| item == :caught }, escalated: outcomes.count { |item| item == :escalated },
       manual: outcomes.count { |item| item == :manual }, missed: outcomes.count { |item| item == :missed },
       total: outcomes.size}
    end

    def outcomes_for(result)
      action = result.dig(:plan, "recommendation", "action")
      selected = result.dig(:selected, :failures)
      result.dig(:scenario, "expected_failures").map do |failure|
        if action == "full_suite"
          :escalated
        elsif action == "manual_review"
          :manual
        elsif selected.include?(failure)
          :caught
        else
          :missed
        end
      end
    end

    def failure_outcomes(results)
      results.flat_map do |result|
        failures = result.dig(:scenario, "expected_failures")
        failures.zip(outcomes_for(result)).map { |failure, outcome| {failure: failure, outcome: outcome} }
      end
    end

    def missed_failures(results)
      results.flat_map do |result|
        failures = result.dig(:scenario, "expected_failures")
        failures.zip(outcomes_for(result)).filter_map do |failure, outcome|
          {scenario: result.dig(:scenario, "name"), risk: result.dig(:scenario, "risk"), failure: failure} if outcome == :missed
        end
      end
    end

    def normal_results
      @results.reject { |result| result.fetch(:calibration) }
    end

    def case_outcomes(results)
      counts = results.group_by { |result| case_outcome(result) }.transform_values(&:size)
      %w[caught clean escalated invalid manual missed skipped].to_h { |outcome| [outcome, counts.fetch(outcome, 0)] }
    end

    def case_outcome(result)
      failures = result.dig(:scenario, "expected_failures")
      return "invalid" if [result.dig(:selected, :mode), result.dig(:full, :mode)].include?(:invalid)
      action = result.dig(:plan, "recommendation", "action")
      return "escalated" if action == "full_suite"
      return "manual" if action == "manual_review"
      return "skipped" if result.dig(:selected, :mode) == :skipped
      return "clean" if failures.empty?
      result.dig(:selected, :failures).empty? ? "missed" : "caught"
    end

    def selected_targets(result)
      return [] if result.fetch(:calibration)
      result.dig(:plan, "targets") || []
    end

    def false_positive_specs(results)
      results.sum { |result| false_positive_specs_for(result).size }
    end

    def false_positive_specs_for(result)
      selected_targets(result) - result.dig(:scenario, "relevant_specs")
    end

    def false_positive_count(results)
      selected = results.sum { |result| selected_targets(result).size }
      false_positives = false_positive_specs(results)
      {numerator: false_positives, denominator: selected, rate: ratio(false_positives, selected)}
    end

    def unknown_counts(results)
      paths = results.sum { |result| Array(result.dig(:plan, "unmapped")).size + Array(result.dig(:plan, "unsupported")).size }
      sources = results.sum { |result| Array(result.dig(:plan, "changed")).size }
      {unmapped_or_unsupported_paths: paths, changed_paths: sources, rate: ratio(paths, sources)}
    end

    def calibration
      runs = @results.select { |result| result.fetch(:calibration) }
      detected = runs.any? && runs.all? do |result|
        result.dig(:selected, :failures).empty? && result.dig(:full, :failures).any? &&
          (result.dig(:scenario, "expected_failures") - result.dig(:full, :failures)).empty?
      end
      gate_run = runs.select { |result| result.fetch(:calibration) == "high_risk_gate" }
      {runs: runs.size, deliberate_false_negative_detected: detected,
       high_risk_miss_blocks_promotion: gate_run.any? && gate_for(gate_run)[:status] == "blocked",
       missed_failures: runs.flat_map { |result| result.dig(:scenario, "expected_failures") - result.dig(:selected, :failures) }.uniq.sort}
    end

    def promotion_gate
      gate_for(normal_results)
    end

    def gate_for(results)
      high_risk_misses = results.select { |result| result.dig(:scenario, "risk") == "high" }
        .flat_map { |result| outcomes_for(result).zip(result.dig(:scenario, "expected_failures")) }
        .filter_map { |outcome, failure| failure if outcome == :missed }
      {status: high_risk_misses.empty? ? "eligible_within_corpus" : "blocked",
       unexplained_high_risk_misses: high_risk_misses}
    end

    def validate_calibration!(checks)
      raise "false-negative calibration failed" unless checks.fetch(:deliberate_false_negative_detected)
      raise "high-risk gate calibration failed" unless checks.fetch(:high_risk_miss_blocks_promotion)
    end

    def ratio(numerator, denominator)
      denominator.zero? ? nil : (numerator.to_f / denominator)
    end

    def ratio_summary(numerator, denominator)
      {numerator: numerator, denominator: denominator, rate: ratio(numerator, denominator)}
    end
  end
end
