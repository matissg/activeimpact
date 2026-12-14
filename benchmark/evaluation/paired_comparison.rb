# frozen_string_literal: true

require_relative "statistics"
require_relative "run_metrics"

module ActiveImpactWorkflowEvaluation
  class PairedComparison
    def initialize(data)
      @data = data
    end

    def comparisons
      CONDITIONS.drop(1).map do |condition|
        {baseline: "baseline", condition: condition,
         metrics: COMPARISON_METRICS.each_with_index.to_h do |metric, index|
           [metric, paired_summary(condition, metric, index)]
         end}
      end
    end

    def results
      tasks.each_with_index.flat_map do |task, task_index|
        (1..repetitions).map do |replicate|
          runs = task.fetch("runs").select { |run| run.fetch("replicate") == replicate }
          {task: task_index + 1, replicate: replicate,
           conditions: CONDITIONS.to_h { |condition| [condition, run_summary(task, find_run(runs, condition))] }}
        end
      end
    end

    private

    def paired_summary(condition, metric, index)
      rows = tasks.each_with_index.filter_map do |task, task_index|
        deltas = paired_run_deltas(task, condition, metric)
        {task: task_index + 1, paired_runs: deltas.size, mean_delta: average(deltas)} unless deltas.empty?
      end
      values = rows.map { |row| row.fetch(:mean_delta) }
      stats = Statistics.summarize(values, seed: bootstrap_seed(condition, index))
      {unit: unit(metric), sample_size: values.size, paired_runs: rows.sum { |row| row.fetch(:paired_runs) },
       mean_delta: stats.fetch(:mean), standard_deviation: stats.fetch(:standard_deviation),
       standard_error: stats.fetch(:standard_error), confidence_interval: stats.fetch(:confidence_interval),
       task_deltas: rows.map { |row| row.merge(mean_delta: rounded(row.fetch(:mean_delta))) }}
    end

    def paired_run_deltas(task, condition, metric)
      (1..repetitions).filter_map do |replicate|
        runs = task.fetch("runs").select { |run| run.fetch("replicate") == replicate }
        before = comparison_value(task, find_run(runs, "baseline"), metric)
        after = comparison_value(task, find_run(runs, condition), metric)
        after - before if before && after
      end
    end

    def comparison_value(task, run, metric)
      if metric == :pass_rate
        return 100.0 if run.fetch("status") == "passed"
        return 0.0
      end
      return behavior_rate(task, run) if metric == :missed_behavior_rate
      RunMetrics.value(run, metric)
    end

    def run_summary(task, run)
      assessed = run["assessed_behavior"]
      {order: run.fetch("order"), status: run.fetch("status"), assessed_checks: assessed&.size,
       missed_checks: run["missed_behavior"]&.size, missed_behavior_rate: behavior_rate(task, run),
       metrics: RUN_METRICS.to_h { |metric| [metric, RunMetrics.value(run, metric)] }}
    end

    def behavior_rate(task, run)
      assessed = run["assessed_behavior"]
      return if assessed.nil? || assessed.empty?
      run.fetch("missed_behavior").size.to_f / assessed.size
    end

    def find_run(runs, condition)
      runs.find { |run| run.fetch("condition") == condition }
    end

    def tasks
      @tasks ||= @data.fetch("tasks").sort_by { |task| task.fetch("id") }
    end

    def repetitions
      @data.dig("protocol", "repetitions")
    end

    def bootstrap_seed(condition, index)
      @data.dig("protocol", "seed") + CONDITIONS.index(condition) * 100 + index
    end

    def unit(metric)
      return "percentage_points" if metric == :pass_rate
      return "proportion" if metric == :missed_behavior_rate
      return "seconds" if metric == :elapsed_seconds
      return "tokens" if %i[input_tokens cached_input_tokens output_tokens].include?(metric)
      "count"
    end

    def average(values)
      values.sum.to_f / values.size
    end

    def rounded(value)
      value&.round(6)
    end
  end

  private_constant :PairedComparison
end
