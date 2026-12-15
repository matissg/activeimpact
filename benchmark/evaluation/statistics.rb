# frozen_string_literal: true

module ActiveImpactWorkflowEvaluation
  class Statistics
    BOOTSTRAP_ITERATIONS = 2_000

    def self.summarize(values, seed:)
      deviation = standard_deviation(values)
      {mean: rounded(mean(values)), standard_deviation: rounded(deviation),
       standard_error: rounded(deviation && deviation / Math.sqrt(values.size)),
       confidence_interval: confidence_interval(values, seed)}
    end

    def self.mean(values)
      return if values.empty?
      values.sum.to_f / values.size
    end

    def self.standard_deviation(values)
      return if values.size < 2
      average = mean(values)
      Math.sqrt(values.sum { |value| (value - average)**2 } / (values.size - 1))
    end

    def self.confidence_interval(values, seed)
      return if values.size < 2
      bootstrap = bootstrap_means(values, seed).sort
      {method: "95% percentile bootstrap over tasks", lower: rounded(percentile(bootstrap, 0.025)),
       upper: rounded(percentile(bootstrap, 0.975)), iterations: BOOTSTRAP_ITERATIONS}
    end

    def self.bootstrap_means(values, seed)
      random = Random.new(seed)
      Array.new(BOOTSTRAP_ITERATIONS) do
        mean(Array.new(values.size) { values[random.rand(values.size)] })
      end
    end

    def self.percentile(sorted_values, fraction)
      index = ((sorted_values.size - 1) * fraction).round
      sorted_values.fetch(index)
    end

    def self.rounded(value)
      value&.round(6)
    end

    private_class_method :mean, :standard_deviation, :confidence_interval,
      :bootstrap_means, :percentile, :rounded
    private_constant :BOOTSTRAP_ITERATIONS
  end

  private_constant :Statistics
end
