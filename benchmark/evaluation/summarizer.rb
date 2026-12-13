# frozen_string_literal: true

require_relative "schema"
require_relative "run_metrics"
require_relative "paired_comparison"

module ActiveImpactWorkflowEvaluation
  class Summarizer
    def initialize(document)
      @data = Schema.new(document).validate!
      @pairing = PairedComparison.new(@data)
    end

    def to_h
      conditions = condition_summaries
      comparisons = @pairing.comparisons.map do |comparison|
        outcome = conditions.fetch(comparison.fetch(:condition)).dig(:behavioral_gate, :outcome)
        comparison.merge(behavioral_outcome: outcome)
      end
      {schema_version: 1, data_class: @data.fetch("data_class"), protocol: protocol_summary,
       token_accounting: token_accounting, conditions: conditions,
       comparisons: comparisons, paired_results: @pairing.results}
    end

    private

    def protocol_summary
      protocol = @data.fetch("protocol").slice("model", "effort", "context", "tools", "seed", "repetitions")
      protocol["starting_revision"] = @data.fetch("protocol").fetch("starting_revision") if @data["data_class"] == "synthetic"
      protocol
    end

    def token_accounting
      {input_tokens: "includes cached_input_tokens", cached_input_tokens: "subset of input_tokens; never added again"}
    end

    def condition_summaries
      CONDITIONS.to_h { |condition| [condition, condition_summary(condition)] }
    end

    def condition_summary(condition)
      entries = entries_for(condition)
      statuses = entries.map { |_, run| run.fetch("status") }.tally
      missed = missed_summary(entries)
      {outcomes: {passed: statuses.fetch("passed", 0), failed: statuses.fetch("failed", 0),
                  timeout: statuses.fetch("timeout", 0), total: entries.size,
                  pass_rate: rate(statuses.fetch("passed", 0), entries.size)},
       behavioral_gate: behavioral_gate(statuses, missed), missed_behavior: missed,
       metrics: metrics_summary(entries)}
    end

    def behavioral_gate(statuses, missed)
      failed = statuses.fetch("failed", 0).positive? || statuses.fetch("timeout", 0).positive?
      failed ||= missed.fetch(:missed_checks).positive? || missed.fetch(:unassessed_checks).positive?
      {outcome: failed ? "failed" : "passed"}
    end

    def missed_summary(entries)
      checks = entries.sum { |_, run| Array(run["assessed_behavior"]).size }
      expected = entries.sum { |task, _| task.fetch("acceptance_ids").size }
      missed = entries.sum { |_, run| Array(run["missed_behavior"]).size }
      incomplete = entries.count { |task, run| Array(run["assessed_behavior"]).size < task.fetch("acceptance_ids").size }
      {completed_checks: checks - missed, missed_checks: missed, assessed_checks: checks,
       unassessed_checks: expected - checks,
       incomplete_runs: incomplete, rate: rate(missed, checks)}
    end

    def metrics_summary(entries)
      RUN_METRICS.to_h do |metric|
        values = entries.filter_map { |_, run| RunMetrics.value(run, metric) }
        [metric.to_sym, {observed: values.size, missing: entries.size - values.size,
                         sum: values.empty? ? nil : rounded(values.sum), mean: rounded(average(values))}]
      end
    end

    def entries_for(condition)
      @data.fetch("tasks").flat_map do |task|
        task.fetch("runs").select { |run| run.fetch("condition") == condition }.map { |run| [task, run] }
      end
    end

    def rate(numerator, denominator)
      numerator.to_f / denominator if denominator.positive?
    end

    def average(values)
      values.empty? ? nil : values.sum.to_f / values.size
    end

    def rounded(value)
      value&.round(6)
    end
  end
end
