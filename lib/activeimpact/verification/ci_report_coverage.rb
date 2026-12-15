# frozen_string_literal: true

require "json"

module ActiveImpact
  class Verification::CiReportCoverage
    def self.read(source)
      raise ArgumentError unless source.valid_encoding? && source.encoding == Encoding::UTF_8
      resultsets = Verification::CiReportFile.parse_json(source)
      raise ArgumentError unless resultsets.is_a?(Hash) && resultsets.any? && resultsets.size <= 100
      files = resultsets.values.flat_map { |result| file_coverages(result) }
      raise ArgumentError if files.empty? || files.size > 10_000
      summarize(files)
    rescue JSON::ParserError
      raise ArgumentError
    end

    def self.file_coverages(result)
      coverage = result.is_a?(Hash) ? result["coverage"] : nil
      raise ArgumentError unless coverage.is_a?(Hash) && coverage.any?
      coverage.map do |path, lines|
        raise ArgumentError unless path.is_a?(String) && !path.empty? && lines.is_a?(Array) && lines.size <= 1_000_000
        [path, lines.map { |count| valid_count(count) }]
      end
    end

    def self.valid_count(value)
      return if value.nil?
      raise ArgumentError unless value.is_a?(Integer) && value.between?(0, 2**31 - 1)
      value
    end

    def self.summarize(files)
      lines = {}
      files.each { |path, values| merge_lines(lines, path, values) }
      executable = lines.values.count { |hits| !hits.nil? }
      covered = lines.values.count { |hits| hits&.positive? }
      {files: files.map(&:first).uniq.size, covered: covered, executable: executable,
       branch_coverage: "unavailable", attribution: "unmapped", gate: "not_assessed"}
    end

    def self.merge_lines(target, path, values)
      values.each_with_index do |count, index|
        key = [path, index]
        target[key] = [target[key], count].compact.max if count || target.key?(key)
      end
    end
    private_class_method :file_coverages, :valid_count, :summarize, :merge_lines
  end
end
