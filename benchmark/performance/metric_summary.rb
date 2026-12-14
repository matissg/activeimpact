# frozen_string_literal: true

module ActiveImpactBenchmark
  class MetricSummary
    FIELDS = %w[seconds output_bytes stderr_bytes parse_count git_open3_calls git_system_calls].freeze
    private_constant :FIELDS

    def self.summarize(samples)
      FIELDS.to_h do |field|
        [field, statistics(samples.map { |sample| sample.fetch(field) })]
      end.merge(signature: samples.map { |sample| sample.fetch("signature") }.uniq,
        facts: samples.first.fetch("facts"))
    end

    def self.statistics(values)
      sorted = values.sort
      {n: sorted.size, median: median(sorted), p95: percentile(sorted, 0.95),
       min: sorted.first, max: sorted.last}
    end

    def self.median(sorted)
      middle = sorted.size / 2
      return sorted[middle] if sorted.size.odd?
      (sorted[middle - 1] + sorted[middle]) / 2.0
    end
    private_class_method :median

    def self.percentile(values, percentile)
      values[[(values.size * percentile).ceil - 1, 0].max]
    end
    private_class_method :percentile
  end
end
