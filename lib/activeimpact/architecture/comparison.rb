# frozen_string_literal: true

require_relative "source_group"

module ActiveImpact
  module Architecture
    class Comparison
      def initialize(baseline:, current:, files:, edges:)
        @baseline, @current, @files, @edges = baseline, current, files, edges
        @relationship_examples = relationship_example_index
        @relationships = relation_changes
        @metrics = ComparisonMetrics.new(baseline, current, files,
          added_relationships: @relationships[:added]).to_h
      end

      def to_h
        {
          analyzer_version_changed: value(@baseline, "analyzer_version") != value(@current, "analyzer_version"),
          complete: @metrics[:complete], confidence: @metrics[:confidence], totals: @metrics[:totals],
          groups: @metrics[:groups], relationships: @relationships, warnings: warning_changes,
          incomplete_scope: @metrics[:incomplete_scope], observations: @metrics[:observations]
        }
      end

      def summary_lines(verbose: false)
        lines = ["Architecture comparison · #{@metrics[:confidence]}"]
        lines << "Project: #{format_change(@metrics[:totals][:application][:physical_lines], "application Ruby lines")}"
        lines.concat(group_lines(verbose ? nil : 5))
        lines.concat(relationship_lines(verbose ? nil : 3))
        lines.concat(warning_lines(verbose ? nil : 3))
        append_incomplete(lines, verbose) unless @metrics[:complete]
        lines << "Analyzer version changed; shared metric definitions remain compatible." if value(@baseline, "analyzer_version") != value(@current, "analyzer_version")
        lines
      end

      private

      def value(hash, key)
        return unless hash.respond_to?(:key?)
        hash.key?(key.to_sym) ? hash[key.to_sym] : hash[key]
      end

      def relation_changes
        before = normalized_relationships(value(@baseline, "relationships"))
        after = normalized_relationships(value(@current, "relationships"))
        {added: (after.keys - before.keys).sort.map { |key| after[key].merge(current_example: example_path(after[key])) },
         removed: (before.keys - after.keys).sort.map { |key| before[key] }}
      end

      def normalized_relationships(rows)
        rows.to_h do |row|
          item = {from: value(row, "from"), to: value(row, "to"), evidence: value(row, "evidence").to_s}
          [[item[:from], item[:to], item[:evidence]].join("\0"), item]
        end
      end

      def relationship_example_index
        @edges.sort_by { |edge| [edge[:source], edge[:line] || 0, edge[:target]] }.each_with_object({}) do |edge, index|
          from, to = SourceGroup.for(edge[:source]), SourceGroup.for(edge[:target])
          evidence = (edge[:kind] == :dynamic) ? "dynamic" : "static"
          index[[from, to, evidence]] ||= edge[:source] if from != to
        end
      end

      def example_path(relation)
        @relationship_examples[[relation[:from], relation[:to], relation[:evidence]]]
      end

      def warning_changes
        before, after = value(@baseline, "warnings") || {}, value(@current, "warnings") || {}
        (before.keys | after.keys).sort.to_h do |kind|
          [kind, warning_change(value(before, kind) || 0, value(after, kind) || 0)]
        end
      end

      def warning_change(before, after)
        {before: before, after: after, delta: after - before,
         percent: before.zero? ? nil : (((after - before) * 100.0) / before).round(1)}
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

    class ComparisonMetrics
      METRICS = %w[files physical_lines ruby_files ruby_lines template_files template_lines methods long_methods max_decisions].freeze
      CATEGORIES = %w[application library tests specs test_support templates configuration migrations other].freeze

      def initialize(baseline, current, files, added_relationships:)
        @baseline, @current, @files = baseline, current, files
        @relationships_added = added_relationships
        @groups = group_changes
      end

      def to_h
        {complete: complete?, confidence: confidence, totals: total_changes, groups: @groups,
         incomplete_scope: incomplete_scope, observations: observations}
      end

      private

      def value(hash, key)
        return unless hash.respond_to?(:key?)
        hash.key?(key.to_sym) ? hash[key.to_sym] : hash[key]
      end

      def complete?
        value(@baseline, "complete") && value(@current, "complete")
      end

      def confidence
        complete? ? "complete" : "incomplete"
      end

      def metric_change(before, after)
        return {before: before, after: after, delta: nil, percent: nil} unless before.is_a?(Numeric) && after.is_a?(Numeric)
        {before: before, after: after, delta: after - before,
         percent: before.zero? ? nil : (((after - before) * 100.0) / before).round(1)}
      end

      def total_changes
        totals = {}
        %w[indexed_files physical_lines methods long_methods].each do |key|
          totals[key.to_sym] = metric_change(value(value(@baseline, "totals"), key), value(value(@current, "totals"), key))
        end
        CATEGORIES.each { |category| totals[category.to_sym] = category_changes(category) }
        totals
      end

      def category_changes(category)
        before, after = value(value(@baseline, "totals"), category), value(value(@current, "totals"), category)
        %w[files physical_lines].to_h do |key|
          [key.to_sym, metric_change(value(before, key), value(after, key))]
        end
      end

      def group_changes
        (value(@baseline, "groups").keys | value(@current, "groups").keys).sort.to_h do |name|
          before, after = value(@baseline, "groups")[name], value(@current, "groups")[name]
          status = if before
            after ? "continuing" : "removed"
          else
            "added"
          end
          metrics = METRICS.to_h { |key| [key.to_sym, metric_change(value(before, key), value(after, key))] }
          row = {status: status, metrics: metrics, baseline_max_method: method_value(before),
                 current_max_method: current_max_method(name)}
          row[:changed] = changed_group?(row)
          [name, row]
        end
      end

      def method_value(group)
        method = group && value(group, "max_method")
        method && %w[path line name decisions body_lines].to_h { |key| [key.to_sym, value(method, key)] }
      end

      def changed_group?(row)
        row[:status] != "continuing" || row[:metrics].values.any? { |metric| metric[:delta].to_i.nonzero? } ||
          row[:baseline_max_method] != row[:current_max_method]
      end

      def current_max_method(group)
        method = value(value(@current, "groups")[group], "max_method")
        method && %w[path line name decisions body_lines].to_h { |key| [key.to_sym, value(method, key)] }
      end

      def incomplete_scope
        current_files = @files.select { |file| file[:incomplete] }.map { |file| file[:path] }.sort
        {current_files: current_files, baseline_incomplete: !value(@baseline, "complete")}
      end

      def observations
        @groups.filter_map { |name, row| observation(name, row) }
      end

      def observation(name, row)
        added = @relationships_added.select { |relation| relation[:from] == name }
        signals = observation_signals(row, added)
        return if signals.empty? && row[:status] == "continuing"
        {group: name, status: row[:status], ruby_line_delta: row[:metrics][:ruby_lines][:delta],
         physical_line_delta: row[:metrics][:physical_lines][:delta], template_line_delta: row[:metrics][:template_lines][:delta],
         new_dependencies: added, current_max_method: row[:current_max_method],
         signals: signals, explanation: signals.join("; ")}
      end

      def observation_signals(row, added)
        [status_signal(row), growth_signal(row), method_count_signal(row),
          decision_signal(row), focus_signal(row), ("added #{added.size} cross-group dependencies" if added.any?)].compact
      end

      def status_signal(row)
        return "new source group" if row[:status] == "added"
        "group absent in current snapshot" if row[:status] == "removed"
      end

      def growth_signal(row)
        ruby, templates, physical = row[:metrics].values_at(:ruby_lines, :template_lines, :physical_lines).map { |change| change[:delta] }
        lines = [line_growth(ruby, "Ruby physical line"), line_growth(templates, "template physical line")].compact
        return lines.join("; ") if lines.any?
        line_growth(physical, "indexed-input physical line")
      end

      def line_growth(delta, unit)
        return unless delta&.nonzero?
        plural = "s" unless delta.abs == 1
        "#{growth_verb(delta)} by #{delta.abs} #{unit}#{plural}"
      end

      def growth_verb(delta)
        delta.positive? ? "grew" : "contracted"
      end

      def method_count_signal(row)
        delta = row[:metrics][:methods][:delta]
        return unless delta&.nonzero?
        sign = delta.positive? ? "+" : ""
        "method count changed by #{sign}#{delta}"
      end

      def decision_signal(row)
        change = row[:metrics][:max_decisions]
        return unless change[:delta]&.nonzero?
        "maximum method decisions changed by #{change[:delta]} from #{method_location(row[:baseline_max_method])} to #{method_location(row[:current_max_method])}"
      end

      def focus_signal(row)
        before, after = row.values_at(:baseline_max_method, :current_max_method)
        return if before == after || row[:metrics][:max_decisions][:delta].to_i.nonzero?
        "highest-decision method changed from #{method_description(before)} to #{method_description(after)}"
      end

      def method_description(method)
        return "no method" unless method
        "#{method_location(method)}, #{method[:decisions]} decisions, #{method[:body_lines]} body lines"
      end

      def method_location(method)
        method ? "#{method[:path]}:#{method[:line]} (#{method[:name]})" : "no method"
      end
    end
  end
end
