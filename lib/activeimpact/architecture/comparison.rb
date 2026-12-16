# frozen_string_literal: true

require_relative "source_group"
require_relative "comparison_schema"
require_relative "comparison_snapshot"
require_relative "comparison_metrics"

module ActiveImpact
  module Architecture
    class Comparison
      def initialize(baseline:, current:, files:, edges:, layout: nil)
        @baseline, @current = ComparisonSnapshot.normalize(baseline), ComparisonSnapshot.normalize(current)
        @layout = layout
        @relationships = relation_changes(edges)
        @metrics = ComparisonMetrics.new(@baseline, @current, files, relationships: @relationships).to_h
      end

      def to_h
        {
          analyzer_version_changed: @baseline[:analyzer_version] != @current[:analyzer_version],
          complete: @metrics[:complete], confidence: @metrics[:confidence], totals: @metrics[:totals],
          groups: @metrics[:groups], relationships: @relationships, warnings: warning_changes,
          reachability: @metrics[:reachability],
          incomplete_scope: @metrics[:incomplete_scope], observations: @metrics[:observations]
        }
      end

      def summary_lines(verbose: false)
        lines = ["Architecture comparison · #{@metrics[:confidence]}"]
        lines << "Project: #{format_change(@metrics[:totals][:application][:physical_lines], "application Ruby lines")}"
        lines.concat(group_lines(verbose ? nil : 5))
        lines.concat(relationship_lines(verbose ? nil : 3))
        lines.concat(warning_lines(verbose ? nil : 3))
        lines.concat(reachability_lines)
        append_incomplete(lines, verbose) unless @metrics[:complete]
        lines << "Analyzer version changed; shared metric definitions remain compatible." if @baseline[:analyzer_version] != @current[:analyzer_version]
        lines
      end

      private

      def relation_changes(edges)
        before = normalized_relationships(@baseline[:relationships])
        after = normalized_relationships(@current[:relationships])
        added = (after.keys - before.keys).sort
        examples = relationship_examples(edges, added.to_set)
        {added: added.map { |key| after[key].merge(current_example: examples[key]) },
         removed: (before.keys - after.keys).sort.map { |key| before[key] }}
      end

      def normalized_relationships(rows)
        rows.to_h do |row|
          from, to, evidence = row.values_at(:from, :to, :evidence).map(&:to_s)
          [[from, to, evidence], {from: from, to: to, evidence: evidence}]
        end
      end

      def relationship_examples(edges, added)
        return {} if added.empty?
        groups = Hash.new { |hash, path| hash[path] = SourceGroup.for(path, layout: @layout) }
        edges.each_with_object({}) do |edge, index|
          source, target = edge.values_at(:source, :target)
          next if SourceGroup.test?(source, layout: @layout) || SourceGroup.test?(target, layout: @layout)
          key = [groups[source], groups[target], (edge[:kind] == :dynamic) ? "dynamic" : "static"]
          next unless added.include?(key)
          index[key] = source if !index.key?(key) || source < index[key]
        end
      end

      def warning_changes
        before, after = @baseline[:warnings] || {}, @current[:warnings] || {}
        (before.keys | after.keys).sort.to_h do |kind|
          [kind, warning_change(before.fetch(kind, 0), after.fetch(kind, 0))]
        end
      end

      def warning_change(before, after)
        {before: before, after: after, delta: after - before,
         percent: before.zero? ? nil : (((after - before) * 100.0) / before).round(1)}
      end

      def reachability_lines
        @metrics[:reachability].filter_map do |kind, change|
          "Reachability · #{kind.to_s.tr("_", " ")}: #{format_change(change, "files")}" if change[:delta]&.nonzero?
        end
      end

      def group_lines(limit)
        rows = @metrics[:groups].select { |_name, row| row[:changed] }
        shown = limit ? rows.first(limit) : rows
        lines = shown.map { |name, row| group_line(name, row) }
        remaining = rows.size - shown.size
        lines << "#{remaining} more changed groups; see summary.md or audit.json." if remaining.positive?
        lines
      end

      def group_line(name, row)
        metrics = row[:metrics]
        values = ["#{name}: #{row[:status]}", "physical lines #{format_change(metrics[:physical_lines], "lines")}",
          "Ruby lines #{format_change(metrics[:ruby_lines], "lines")}",
          "template lines #{format_change(metrics[:template_lines], "lines")}",
          "files #{format_change(metrics[:files], "files")}", "methods #{format_change(metrics[:methods], "methods")}",
          "long methods #{format_change(metrics[:long_methods], "methods")}",
          "maximum decisions #{format_change(metrics[:max_decisions], "decisions")}",
          "current maximum #{method_location(row[:current_max_method])}"]
        values << "previous maximum #{method_location(row[:baseline_max_method])}" if row[:baseline_max_method] != row[:current_max_method] && row[:baseline_max_method]
        values.join(", ")
      end

      def method_location(method)
        method ? "#{method[:path]}:#{method[:line]} (#{method[:name]})" : "no method"
      end

      def relationship_lines(limit)
        added_rows = limit ? @relationships[:added].first(limit) : @relationships[:added]
        removed_rows = limit ? @relationships[:removed].first(limit) : @relationships[:removed]
        additions = added_rows.map do |row|
          "New #{row[:evidence]} dependency #{row[:from]} → #{row[:to]} (#{row[:current_example] || "current example unavailable"})"
        end
        removals = removed_rows.map { |row| "Removed #{row[:evidence]} dependency #{row[:from]} → #{row[:to]}" }
        additions << "#{@relationships[:added].size - additions.size} more added dependencies; see summary.md or audit.json." if @relationships[:added].size > additions.size
        removals << "#{@relationships[:removed].size - removals.size} more removed dependencies; see summary.md or audit.json." if @relationships[:removed].size > removals.size
        additions + removals
      end

      def warning_lines(limit)
        changes = warning_changes.select { |_kind, change| change[:delta] != 0 }
        shown = limit ? changes.first(limit) : changes
        lines = shown.map { |kind, change| "Warnings · #{kind}: #{format_change(change, "warnings")}" }
        remaining = changes.size - shown.size
        lines << "#{remaining} more warning types changed; see audit.json." if remaining.positive?
        lines
      end

      def append_incomplete(lines, verbose)
        lines << "Discovery was incomplete in one or both snapshots; lower counts are not evidence of improvement."
        files = @metrics[:incomplete_scope]
        if files[:current_files].any?
          shown = verbose ? files[:current_files] : files[:current_files].first(3)
          lines << "Current incomplete files: #{shown.join(", ")}"
          lines << "#{files[:current_files].size - shown.size} more current incomplete files; see audit.json." if files[:current_files].size > shown.size
        end
        lines << "Baseline incomplete locations are not stored in the compact snapshot." if files[:baseline_incomplete]
      end

      def format_change(change, name)
        return "new or removed" if change[:delta].nil?
        percent = change[:percent] ? " (#{signed(change[:percent])}%)" : ""
        "#{change[:before]} → #{change[:after]} (#{signed(change[:delta])}#{percent}) #{name}"
      end

      def signed(value)
        value.positive? ? "+#{value}" : value.to_s
      end
    end
  end
end
