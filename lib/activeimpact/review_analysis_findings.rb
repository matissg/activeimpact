# frozen_string_literal: true

require_relative "review_finding"

module ActiveImpact
  class ReviewAnalysisFindings
    def initialize(index:, changes:, plan:, impact:)
      @index, @changes, @plan, @impact = index, changes, plan, impact
    end

    def to_a
      duplicate_findings + dynamic_findings + warning_findings + unmapped_findings
    end

    private

    def duplicate_findings
      @index.duplicate_fingerprints.filter_map do |fingerprint, group|
        locations = group.filter_map { |value| duplicate_location(value) }.uniq.sort_by { |row| [row[:path], row[:line]] }
        next if locations.size < 2
        changed_location = locations.find { |row| @changes.files.key?(row[:path]) }
        next unless changed_location
        baseline_count, status, confidence = duplicate_status(fingerprint, group)
        ReviewFinding.build(:duplicate_method_body, :advisory, location: changed_location,
          evidence: {previous_occurrences: baseline_count, current_occurrences: locations.size, change_status: status,
                     locations: {total: locations.size, omitted: [locations.size - 10, 0].max, examples: locations.first(10)}},
          evidence_basis: :static_duplicate_comparison, confidence: confidence)
      end
    end

    def duplicate_status(fingerprint, group)
      originals = group.filter_map { |value| @changes.files[duplicate_path(value)] }.uniq
      previous = originals.sum { |path| @index.previous_fingerprints.fetch(path, {}).fetch(fingerprint, 0) }
      comparable = group.all? { |value| comparable_path?(duplicate_path(value)) }
      return [previous, :existing, :high] if previous >= 2
      return [previous, :no_comparable_baseline, :low] unless comparable
      status = if previous.zero?
        :introduced
      else
        (group.size > previous) ? :increased : :unchanged
      end
      [previous, status, :high]
    end

    def comparable_path?(path)
      return false unless @changes.files.key?(path)
      original = @changes.files.fetch(path)
      original.nil? || @index.previous_fingerprints.key?(original)
    end

    def duplicate_path(value)
      value.rpartition(":").first
    end

    def dynamic_findings
      @index.references.flat_map do |path, references|
        next [] unless @changes.files.key?(path)
        references.filter_map { |reference| dynamic_finding(path, references, reference) if reference.kind == :dynamic }
      end
    end

    def dynamic_finding(path, references, reference)
      ReviewFinding.build(:dynamic_reference, :advisory, location: ReviewFinding.location(path, reference.line),
        evidence: dynamic_evidence(path, references, reference),
        evidence_basis: :unresolved_static_reference, confidence: :low)
    end

    def dynamic_evidence(path, references, reference)
      original = @changes.files.fetch(path)
      baseline = original && @index.previous_references.fetch(original, nil)
      previous_count = baseline&.count { |item| item.kind == :dynamic && item.name == reference.name }
      current_count = references.count { |item| item.kind == :dynamic && item.name == reference.name }
      {previous_occurrences: previous_count, current_occurrences: current_count,
       change_status: dynamic_status(original, previous_count, current_count)}
    end

    def dynamic_status(original, previous, current)
      return :introduced unless original
      return :no_comparable_baseline if previous.nil?
      return :introduced if previous.zero?
      return :increased if current > previous
      return :decreased if current < previous
      :unchanged
    end

    def warning_findings
      @impact[:warning_details].filter_map do |warning|
        next unless @changes.files.key?(warning[:path]) || warning[:kind] == :ambiguous_reference ||
          warning[:kind] == :unresolved_constant_prefix
        ReviewFinding.build(warning_code(warning[:kind]), :advisory,
          location: ReviewFinding.location(warning[:path], warning[:line]),
          evidence_basis: :static_analysis_warning, confidence: :low)
      end
    end

    def warning_code(kind)
      case kind
      when :dynamic_reference, :unresolved_dynamic_reference, :unresolved_constant then :dynamic_reference
      when :ambiguous_reference, :unresolved_constant_prefix, :parse_failure, :read_failure,
           :baseline_parse, :unsupported_template then :analysis_incomplete
      else :analysis_warning
      end
    end

    def unmapped_findings
      @plan.unmapped.map do |path|
        ReviewFinding.build(:unmapped_source, :advisory, location: ReviewFinding.location(path),
          evidence_basis: :convention_match_missing, confidence: :medium)
      end
    end

    def duplicate_location(value)
      path, separator, line = value.rpartition(":")
      return unless separator == ":" && line.match?(/\A\d+\z/)
      ReviewFinding.location(path, Integer(line))
    end
  end
  private_constant :ReviewAnalysisFindings
end
