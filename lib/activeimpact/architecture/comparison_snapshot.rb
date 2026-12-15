# frozen_string_literal: true

require_relative "comparison_schema"

module ActiveImpact
  module Architecture
    class ComparisonSnapshot
      def self.normalize(snapshot)
        new(snapshot).to_h
      end

      def initialize(snapshot)
        @values = normalize_fields(snapshot, SNAPSHOT_FIELDS)
        @values[:totals] = normalize_totals(@values[:totals])
        @values[:groups] = normalize_groups(@values[:groups])
        @values[:relationships] = @values[:relationships].map { |row| normalize_fields(row, RELATIONSHIP_FIELDS) }
        @values[:reachability] = normalize_fields(@values[:reachability], REACHABILITY_FIELDS)
      end

      def to_h
        @values
      end

      private

      def normalize_fields(record, fields)
        raise ArgumentError, "Architecture metrics are malformed" unless record.is_a?(Hash)
        fields.to_h do |field|
          wire_name = field.to_s
          raise ArgumentError, "Architecture metrics contain colliding keys" if record.key?(field) && record.key?(wire_name)
          [field, record.fetch(field) { record.fetch(wire_name, nil) }]
        end
      end

      def normalize_totals(totals)
        normalized = normalize_fields(totals, TOTAL_FIELDS)
        CATEGORY_NAMES.each { |category| normalized[category] = normalize_fields(normalized.fetch(category), CATEGORY_METRIC_FIELDS) }
        normalized
      end

      def normalize_groups(groups)
        raise ArgumentError, "Architecture group names must be strings" unless groups.is_a?(Hash) && groups.keys.all?(String)
        groups.to_h { |name, group| [name, normalize_group(group)] }
      end

      def normalize_group(group)
        normalized = normalize_fields(group, GROUP_FIELDS)
        normalized[:max_method] = normalize_fields(normalized[:max_method], METHOD_FIELDS) if normalized[:max_method]
        normalized
      end
    end
  end
end
