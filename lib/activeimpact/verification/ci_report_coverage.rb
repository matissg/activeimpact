# frozen_string_literal: true

require_relative "ci_report_file"

module ActiveImpact
  class Verification::CiReportCoverage
    def self.read(source)
      files = line_counts(source)
      covered = executable = 0
      files.each_value do |lines|
        executable += lines.count { |hits| !hits.nil? }
        covered += lines.count { |hits| hits&.positive? }
      end
      {files: files.size, covered: covered, executable: executable,
       branch_coverage: "unavailable", attribution: "unmapped", gate: "not_assessed"}
    end

    def self.line_counts(source)
      results = Verification::CiReportFile.parse_json(source, max_key_bytes: 4096)
      raise ArgumentError unless results.is_a?(Hash) && results.size.between?(1, 100)
      count = 0
      results.each_value.with_object({}) do |result, files|
        coverage = result.is_a?(Hash) ? result["coverage"] : nil
        raise ArgumentError unless coverage.is_a?(Hash) && coverage.any?
        count += coverage.size
        raise ArgumentError if count > 10_000
        coverage.each do |path, data|
          raise ArgumentError if path.empty?
          merge_lines(files[path] ||= [], data)
        end
      end
    rescue JSON::ParserError
      raise ArgumentError
    end

    def self.merge_lines(lines, data)
      if data.is_a?(Hash)
        raise ArgumentError if data.key?("branches") && !data["branches"].is_a?(Hash)
        data = data["lines"]
      end
      raise ArgumentError unless data.is_a?(Array)
      data.each_with_index do |count, index|
        next if count.nil?
        raise ArgumentError unless count.is_a?(Integer) && count.between?(0, 2**31 - 1)
        lines[index] = count if !lines[index] || count > lines[index]
      end
    end
    private_class_method :merge_lines
  end
end
