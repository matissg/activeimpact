# frozen_string_literal: true

module ActiveImpact
  class Verification::CiReportManifest
    CONCLUSIONS = %w[success failure cancelled].freeze

    def self.valid?(manifest)
      manifest.is_a?(Hash) && manifest.keys.sort == %w[checks coverage expected executions provider provenance schema_version].sort &&
        manifest["schema_version"] == 1 && valid_provenance?(manifest["provenance"]) &&
        valid_scope?(manifest["expected"]) && valid_provider?(manifest["provider"]) &&
        valid_checks?(manifest["checks"], manifest["expected"]) && valid_executions?(manifest["executions"], manifest) &&
        valid_coverage?(manifest["coverage"])
    end

    def self.valid_provenance?(proof)
      fields = %w[base head tested_commit run_kind run_id attempt suite inputs_digest content_digest analyzer_version repository_digest policy_digest eligible_spec_count]
      proof.is_a?(Hash) && proof.keys.sort == fields.sort && sha?(proof.values_at("base", "head", "tested_commit"), 40, 64) &&
        sha?(proof.values_at("inputs_digest", "content_digest", "repository_digest", "policy_digest"), 64, 64) &&
        proof["eligible_spec_count"].is_a?(Integer) && proof["eligible_spec_count"].between?(0, 100_000) &&
        %w[head merge].include?(proof["run_kind"]) && proof["suite"] == "full" && token?(proof["run_id"]) &&
        proof["attempt"].is_a?(Integer) && proof["attempt"].between?(1, 100) && token?(proof["analyzer_version"])
    end

    def self.valid_scope?(expected)
      expected.is_a?(Hash) && expected.keys.sort == %w[checks shards].sort &&
        tokens?(expected["checks"]) && tokens?(expected["shards"])
    end

    def self.valid_provider?(provider)
      provider.is_a?(Hash) && provider.keys.sort == %w[conclusion status].sort &&
        %w[queued in_progress completed cancelled].include?(provider["status"]) &&
        ((provider["status"] == "completed") ? %w[success failure].include?(provider["conclusion"]) :
          [nil, "cancelled"].include?(provider["conclusion"]))
    end

    def self.valid_coverage?(coverage)
      coverage.nil? || coverage.is_a?(Hash) && coverage.keys.sort == %w[format path producer_version].sort &&
        coverage["format"] == "simplecov-resultset" && coverage["path"].is_a?(String) &&
        coverage["producer_version"] == "0.22.0"
    end

    def self.valid_checks?(checks, expected)
      checks.is_a?(Array) && checks.size <= 100 && checks.all? do |row|
        row.is_a?(Hash) && row.keys.sort == %w[conclusion id kind].sort && tokens?([row["id"]]) &&
          %w[tests coverage quality].include?(row["kind"]) && CONCLUSIONS.include?(row["conclusion"])
      end && checks.map { |row| row["id"] }.uniq == checks.map { |row| row["id"] } &&
        (checks.map { |row| row["id"] } - expected.fetch("checks")).empty?
    end

    def self.valid_executions?(rows, manifest)
      rows.is_a?(Array) && rows.size <= 100 && rows.all? { |row| valid_execution?(row, manifest) } &&
        rows.map { |row| row["shard"] }.uniq == rows.map { |row| row["shard"] } &&
        (rows.map { |row| row["shard"] } - manifest.dig("expected", "shards")).empty?
    end

    def self.valid_execution?(row, manifest)
      fields = %w[attempt check conclusion counts junit shard suite]
      row.is_a?(Hash) && row.keys.sort == fields.sort && tokens?([row["shard"], row["check"]]) &&
        row["suite"] == "full" && row["attempt"] == manifest.dig("provenance", "attempt") &&
        manifest.dig("expected", "checks").include?(row["check"]) && CONCLUSIONS.include?(row["conclusion"]) &&
        safe_counts?(row["counts"]) && row["junit"].is_a?(String)
    end

    def self.safe_counts?(counts)
      counts.is_a?(Hash) && (counts.keys - %w[examples failures errors skipped unattributed_errors retries retry_failures retry_errors]).empty? &&
        counts.values.all? { |count| count.is_a?(Integer) && count.between?(0, 100_000) }
    end

    def self.tokens?(items)
      items.is_a?(Array) && items.size.between?(1, 100) && items.all? { |item| token?(item) } && items.uniq == items
    end

    def self.token?(value)
      value.is_a?(String) && value.bytesize.between?(1, 120) && value.match?(/\A[a-zA-Z0-9._-]+\z/)
    end

    def self.sha?(values, minimum, maximum)
      values.all? { |value| value.is_a?(String) && value.bytesize.between?(minimum, maximum) && value.match?(/\A[0-9a-f]+\z/) }
    end

    private_class_method :valid_provenance?, :valid_scope?, :valid_provider?, :valid_coverage?, :valid_checks?,
      :valid_executions?, :valid_execution?, :safe_counts?, :tokens?, :token?, :sha?
  end
end
