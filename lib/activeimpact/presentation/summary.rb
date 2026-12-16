# frozen_string_literal: true

module ActiveImpact
  module Presentation
    module Summary
      SCHEMA_VERSION = 1
      ROW_LIMIT = 5
      LINK_LIMIT = 8
      STRING_LIMIT = 240
      private_constant :SCHEMA_VERSION, :STRING_LIMIT

      def self.options(parser, options, description)
        parser.on("--json", description) { options[:json] = true }
        parser.on("--summary", "Bound JSON evidence and include omission counts") { options[:summary] = true }
      end

      def self.validate(options)
        return unless options[:summary]
        raise ArgumentError, "--summary requires --json" unless options[:json]
        raise ArgumentError, "--summary and --verbose cannot be combined" if options[:verbose]
      end

      def self.payload(command, fields)
        bounded_strings({view: "summary", schema_version: SCHEMA_VERSION, command: command,
                         full_evidence: "Omit --summary for full JSON."}.merge(fields))
      end

      def self.rows(collection, limit: ROW_LIMIT)
        examples = collection.first(limit)
        examples = examples.map { |item| yield(item) } if block_given?
        {total: collection.size, omitted: collection.size - examples.size, examples: examples}
      end

      def self.snapshot(snapshot, comparison)
        payload("snapshot", {
          analyzer_version: snapshot[:analyzer_version], complete: snapshot[:complete], provenance: snapshot[:provenance],
          project_roots: snapshot[:project_roots], layout_omissions: rows(snapshot[:layout_omissions] || []),
          totals: snapshot[:totals], reachability: snapshot[:reachability], counts: snapshot[:observation_counts],
          warnings: warning_counts(snapshot[:warnings]),
          comparison: comparison && comparison_fields(comparison.to_h),
          review_leads: rows(snapshot[:review_leads]),
          inspect_hint: "Use activeimpact inspect PATH for file evidence and activeimpact audit --output DIR for groups."
        })
      end

      def self.comparison_fields(comparison)
        changed = comparison[:groups].select { |_name, row| row[:changed] }
        {complete: comparison[:complete], confidence: comparison[:confidence],
         analyzer_version_changed: comparison[:analyzer_version_changed],
         incomplete_scope: {baseline_incomplete: comparison[:incomplete_scope][:baseline_incomplete],
                            current_files: rows(comparison[:incomplete_scope][:current_files])},
         relationships: comparison[:relationships].transform_values { |links| rows(links) },
         group_count: comparison[:groups].size, changed_groups: rows(changed) { |(name, row)| row.merge(group: name) },
         totals: comparison[:totals], reachability: comparison[:reachability],
         warning_changes: rows(comparison[:warnings].reject { |_kind, change| change[:delta].zero? }) { |(kind, change)| change.merge(kind: kind) }}
      end

      def self.inspection(result)
        payload("inspect", {
          path: result[:path], classification: result[:classification], discovery: result[:discovery],
          constants: rows(result[:constants]), methods: rows(result[:methods]) { |method| method.slice(:name, :line, :decisions, :lines) },
          incoming_production_callers: references(result[:incoming_production_callers]),
          incoming_test_references: references(result[:incoming_test_references]),
          outgoing_dependencies: references(result[:outgoing_dependencies]),
          spec_matches: rows(result[:spec_matches]) { |(path, reasons)| {path: path, reasons: rows(reasons)} },
          fallback_causes: rows(result[:fallback_causes]),
          local_uncertainty: rows(result[:local_uncertainty]) { |warning| diagnostic(warning) }
        })
      end

      def self.references(groups)
        rows(groups) do |(path, locations)|
          {path: path, locations: rows(locations, limit: LINK_LIMIT) { |edge| reference(edge) }}
        end
      end

      def self.reference(edge)
        result = edge.slice(:source, :target, :kind, :line, :historical)
        detail = edge[:detail]
        result[:detail] = detail if detail&.match?(/\A(?:::)?[A-Z]\w*(?:::[A-Z]\w*)*\z/)
        result
      end

      def self.diagnostic(warning)
        warning.slice(:path, :line, :kind)
      end

      def self.warning_counts(warnings)
        {total: warnings.values.sum, kinds: rows(warnings.sort_by { |kind, count| [-count, kind] }) { |(kind, count)| {kind: kind, count: count} }}
      end

      def self.bounded_strings(value)
        case value
        when Hash then value.transform_values { |item| bounded_strings(item) }
        when Array then value.map { |item| bounded_strings(item) }
        when String
          return "[absolute path omitted]" if value.start_with?("/", "~", "\\\\") || value.match?(/\A[A-Za-z]:[\\\/]/)
          return value if value.bytesize <= STRING_LIMIT
          "#{value.byteslice(0, STRING_LIMIT - 3).scrub("")}…"
        else value
        end
      end
    end
  end
end
