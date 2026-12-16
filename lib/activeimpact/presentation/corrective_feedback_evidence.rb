# frozen_string_literal: true

module ActiveImpact
  module Presentation
    class CorrectiveFeedbackEvidence
      SIZE_FIELDS = %i[previous_size current_size signed_change previous_limit limit allowed previous_excess
        existing_debt required_reduction].freeze
      SIZE_STATUSES = %w[missing_baseline new_definition ambiguous_baseline limit_changed resolved improved
        unchanged first_crossing growth_of_existing_debt].freeze
      REFERENCE_STATUSES = %w[introduced increased decreased unchanged no_comparable_baseline].freeze
      private_constant :SIZE_FIELDS, :SIZE_STATUSES, :REFERENCE_STATUSES

      def initialize(field_reader:, location_filter:)
        @field, @location = field_reader, location_filter
      end

      def instruction(code, evidence)
        return unless %w[size_growth existing_size_debt].include?(code.to_s)
        status = @field.call(evidence, :change_status).to_s
        return "The definition is smaller than baseline; no size correction is required." if %w[improved resolved].include?(status)
        return "The baseline has multiple matching definitions; review the measured size against the correct definition." if status == "ambiguous_baseline"
        "The measured size is unchanged; no reduction is required for this change." if status == "unchanged"
      end

      def basis(value)
        value if CorrectiveFeedbackRule::EVIDENCE_BASES.include?(value)
      end

      def confidence(value)
        value if CorrectiveFeedbackRule::CONFIDENCES.include?(value)
      end

      def for(code, evidence)
        return size_evidence(evidence) if %w[size_growth existing_size_debt].include?(code.to_s)
        return related_locations(evidence) if code.to_s == "duplicate_method_body"
        return reference_evidence(evidence) if code.to_s == "dynamic_reference"
        {}
      end

      private

      def size_evidence(evidence)
        result = SIZE_FIELDS.filter_map do |key|
          value = @field.call(evidence, key)
          [key, value] if value == true || value == false || value.is_a?(Integer)
        end.to_h
        status = @field.call(evidence, :change_status).to_s
        result[:change_status] = status if SIZE_STATUSES.include?(status)
        result
      end

      def related_locations(evidence)
        details = @field.call(evidence, :locations) || {}
        rows = @field.call(details, :examples) || details
        locations = Array(rows).filter_map { |item| @location.call(item) }.first(3)
        total = @field.call(details, :total) || locations.size
        {total: total, omitted: [total - locations.size, 0].max, examples: locations}
      end

      def reference_evidence(evidence)
        result = %i[previous_occurrences current_occurrences].filter_map do |key|
          value = @field.call(evidence, key)
          [key, value] if value.is_a?(Integer)
        end.to_h
        status = @field.call(evidence, :change_status).to_s
        result[:change_status] = status if REFERENCE_STATUSES.include?(status)
        result
      end
    end
    private_constant :CorrectiveFeedbackEvidence
  end
end
