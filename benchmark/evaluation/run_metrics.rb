# frozen_string_literal: true

module ActiveImpactWorkflowEvaluation
  class RunMetrics
    def self.value(run, metric)
      wire_key = metric.to_s
      return run.dig("usage", wire_key) if %i[input_tokens cached_input_tokens output_tokens].include?(metric)
      run.fetch(wire_key)
    end
  end

  private_constant :RunMetrics
end
