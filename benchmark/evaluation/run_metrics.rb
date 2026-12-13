# frozen_string_literal: true

module ActiveImpactWorkflowEvaluation
  class RunMetrics
    def self.value(run, metric)
      return run.dig("usage", metric) if %w[input_tokens cached_input_tokens output_tokens].include?(metric)
      run.fetch(metric)
    end
  end

  private_constant :RunMetrics
end
