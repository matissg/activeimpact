# frozen_string_literal: true

require "json"
require_relative "overview"

module ActiveImpact
  module Architecture
    class Snapshot
      CATEGORY_METRICS = %w[files physical_lines].freeze
      PROJECT_METRICS = %w[indexed_files physical_lines methods long_methods].freeze
      REQUIRED_METRICS = %w[files physical_lines ruby_files ruby_lines template_files template_lines methods long_methods max_decisions].freeze
      PARENT_METRICS = REQUIRED_METRICS.freeze
      CATEGORIES = %w[application library tests specs test_support templates configuration migrations other].freeze
      COMMAND_HINT = "Generate one with `activeimpact audit --output DIR`."

      def self.load(path)
        raise ArgumentError, "Cannot read architecture snapshot. Expected a regular file at #{path.inspect}" unless File.file?(path)
        snapshot = JSON.parse(File.read(path))
        validate(snapshot)
        snapshot
      rescue JSON::ParserError, SystemCallError => error
        raise ArgumentError, "Cannot read architecture snapshot #{path.inspect}: #{error.message}. #{COMMAND_HINT}"
      end

      def self.validate(snapshot)
        raise ArgumentError, incompatible_message unless compatible?(snapshot)
        raise ArgumentError, malformed_message("groups") unless valid_groups?(snapshot["groups"])
        raise ArgumentError, malformed_message("parent totals") unless valid_parent_totals?(snapshot["parent_totals"])
        raise ArgumentError, malformed_message("totals") unless valid_totals?(snapshot["totals"])
        raise ArgumentError, malformed_message("warning counts") unless valid_warnings?(snapshot["warnings"])
        raise ArgumentError, malformed_message("relationships") unless valid_relationships?(snapshot["relationships"])
        raise ArgumentError, malformed_message("test relationships") unless valid_test_relationships?(snapshot["test_relationships"])
        raise ArgumentError, malformed_message("duplicates") unless valid_duplicates?(snapshot["duplicates"])
        raise ArgumentError, malformed_message("reachability") unless valid_reachability?(snapshot["reachability"])
        raise ArgumentError, malformed_message("review leads") unless valid_review_leads?(snapshot["review_leads"])
        raise ArgumentError, malformed_message("provenance") unless valid_provenance?(snapshot["provenance"])
        raise ArgumentError, malformed_message("observation counts") unless valid_observation_counts?(snapshot)
        raise ArgumentError, malformed_message("completeness") unless [true, false].include?(snapshot["complete"])
      end

      def self.compatible?(snapshot)
        snapshot.is_a?(Hash) && snapshot["schema_version"] == Overview::SCHEMA_VERSION &&
          snapshot["snapshot_kind"] == "complete_architecture" &&
          snapshot["scope"] == "project-relative-index-v1" && snapshot["grouping"] == SourceGroup::GROUPING_ID &&
          snapshot["metrics_version"] == Overview::METRICS_VERSION &&
          snapshot["totals"].is_a?(Hash) && snapshot["warnings"].is_a?(Hash) &&
          snapshot["analyzer_version"].is_a?(String)
      end

      def self.valid_groups?(groups)
        groups.is_a?(Hash) && groups.all? do |_name, metrics|
          metrics.is_a?(Hash) && REQUIRED_METRICS.all? { |key| nonnegative_integer?(metrics[key]) } &&
            metrics.key?("max_method") && valid_max_method?(metrics["max_method"]) &&
            %w[incoming_static_groups outgoing_static_groups incoming_dynamic_groups outgoing_dynamic_groups].all? { |key| string_array?(metrics[key]) } &&
            %w[test_incoming_files test_outgoing_files].all? { |key| nonnegative_integer?(metrics[key]) }
        end
      end

      def self.valid_max_method?(method)
        return true if method.nil?
        method.is_a?(Hash) && method["path"].is_a?(String) && method["name"].is_a?(String) &&
          method["line"].is_a?(Integer) && method["line"] > 0 &&
          %w[decisions body_lines].all? { |key| nonnegative_integer?(method[key]) }
      end

      def self.valid_totals?(totals)
        PROJECT_METRICS.all? { |key| nonnegative_integer?(totals[key]) } &&
          CATEGORIES.all? do |category|
            totals[category].is_a?(Hash) &&
              CATEGORY_METRICS.all? { |key| nonnegative_integer?(totals[category][key]) }
          end
      end

      def self.valid_parent_totals?(totals)
        totals.is_a?(Hash) && totals.all? do |_name, metrics|
          metrics.is_a?(Hash) && PARENT_METRICS.all? { |key| nonnegative_integer?(metrics[key]) }
        end
      end

      def self.valid_warnings?(warnings)
        warnings.is_a?(Hash) && warnings.values.all? { |count| nonnegative_integer?(count) }
      end

      def self.valid_relationships?(rows)
        rows.is_a?(Array) && rows.all? do |row|
          row.is_a?(Hash) && %w[from to].all? { |key| row[key].is_a?(String) } &&
            %w[static dynamic].include?(row["evidence"])
        end
      end

      def self.valid_test_relationships?(rows)
        rows.is_a?(Array) && rows.all? do |row|
          row.is_a?(Hash) && %w[from to].all? { |key| row[key].is_a?(String) }
        end
      end

      def self.valid_duplicates?(duplicates)
        duplicates.is_a?(Hash) && nonnegative_integer?(duplicates["groups"]) &&
          nonnegative_integer?(duplicates["examples_omitted"]) &&
          duplicates["examples"].is_a?(Array) && duplicates["examples"].all? { |row| string_array?(row) } &&
          duplicates["groups"] == duplicates["examples"].size + duplicates["examples_omitted"]
      end

      def self.valid_reachability?(reachability)
        reachability.is_a?(Hash) && %w[reachable dynamic_only spec_only without_references].all? do |key|
          nonnegative_integer?(reachability[key])
        end
      end

      def self.valid_review_leads?(leads)
        leads.is_a?(Array) && leads.all? do |lead|
          lead.is_a?(Hash) && %w[kind location metric reason].all? { |key| lead[key].is_a?(String) } &&
            nonnegative_integer?(lead["value"])
        end
      end

      def self.valid_provenance?(provenance)
        provenance.is_a?(Hash) && provenance.key?("revision") && %w[clean dirty unknown].include?(provenance["state"]) &&
          (provenance["revision"].nil? || provenance["revision"].is_a?(String))
      end

      def self.valid_observation_counts?(snapshot)
        counts = snapshot["observation_counts"]
        sources = %w[groups parent_totals relationships test_relationships review_leads]
        counts.is_a?(Hash) && sources.all? do |name|
          counts[name] == snapshot[name].size
        end && counts["warning_kinds"] == snapshot["warnings"].size &&
          counts.values.all? { |value| nonnegative_integer?(value) }
      end

      def self.string_array?(values)
        values.is_a?(Array) && values.all? { |value| value.is_a?(String) }
      end

      def self.nonnegative_integer?(value)
        value.is_a?(Integer) && value >= 0
      end

      def self.incompatible_message
        "Incompatible architecture snapshot. #{COMMAND_HINT}"
      end

      def self.malformed_message(detail)
        "Malformed architecture snapshot #{detail}. #{COMMAND_HINT}"
      end
    end
  end
end
