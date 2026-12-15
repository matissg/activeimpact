# frozen_string_literal: true

require_relative "comparison_schema"

module ActiveImpact
  module Architecture
    class ComparisonMetrics
      def initialize(baseline, current, files, relationships:)
        @baseline, @current, @files = baseline, current, files
        @links = relationship_changes_by_group(relationships)
        @groups = group_changes
      end

      def to_h
        {complete: complete?, confidence: confidence, totals: total_changes, groups: @groups,
         incomplete_scope: incomplete_scope, observations: observations, reachability: reachability_changes}
      end

      private

      def complete?
        @baseline[:complete] && @current[:complete]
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
        %i[indexed_files physical_lines methods long_methods].each do |key|
          totals[key] = metric_change(@baseline[:totals][key], @current[:totals][key])
        end
        CATEGORY_NAMES.each { |category| totals[category] = category_changes(category) }
        totals
      end

      def category_changes(category)
        before, after = @baseline[:totals][category], @current[:totals][category]
        CATEGORY_METRIC_FIELDS.to_h do |key|
          [key, metric_change(before[key], after[key])]
        end
      end

      def reachability_changes
        before, after = @baseline[:reachability], @current[:reachability]
        REACHABILITY_FIELDS.to_h do |key|
          [key, metric_change(before[key], after[key])]
        end
      end

      def relationship_changes_by_group(relationships)
        changes = {}
        relationships.each do |status, rows|
          rows.each do |relation|
            (changes[relation[:from]] ||= Hash.new { |hash, key| hash[key] = [] })[[:outgoing, status]] << relation
            (changes[relation[:to]] ||= Hash.new { |hash, key| hash[key] = [] })[[:incoming, status]] << relation
          end
        end
        changes
      end

      def group_changes
        baseline, current = @baseline[:groups], @current[:groups]
        (baseline.keys | current.keys).sort.to_h do |name|
          before, after = baseline[name], current[name]
          status = if before
            after ? "continuing" : "removed"
          else
            "added"
          end
          metrics = GROUP_METRIC_FIELDS.to_h { |key| [key, metric_change(before&.fetch(key), after&.fetch(key))] }
          row = {status: status, metrics: metrics, baseline_max_method: method_value(before),
                 current_max_method: method_value(after)}
          row[:changed] = @links.key?(name) || changed_group?(row)
          [name, row]
        end
      end

      def method_value(group)
        group&.fetch(:max_method)
      end

      def changed_group?(row)
        row[:status] != "continuing" || row[:metrics].values.any? { |metric| metric[:delta].to_i.nonzero? } ||
          row[:baseline_max_method] != row[:current_max_method]
      end

      def incomplete_scope
        current_files = @files.select { |file| file[:incomplete] }.map { |file| file[:path] }.sort
        {current_files: current_files, baseline_incomplete: !@baseline[:complete]}
      end

      def observations
        @groups.filter_map { |name, row| observation(name, row) }
      end

      def observation(name, row)
        links = @links.fetch(name, {})
        added = links.fetch([:outgoing, :added], [])
        signals = observation_signals(row) + relationship_signals(links)
        return if signals.empty? && row[:status] == "continuing"
        {group: name, status: row[:status], ruby_line_delta: row[:metrics][:ruby_lines][:delta],
         physical_line_delta: row[:metrics][:physical_lines][:delta], template_line_delta: row[:metrics][:template_lines][:delta],
         new_dependencies: added, current_max_method: row[:current_max_method],
         signals: signals, explanation: signals.join("; ")}
      end

      def observation_signals(row)
        [status_signal(row), growth_signal(row), method_count_signal(row), decision_signal(row), focus_signal(row)].compact
      end

      def relationship_signals(links)
        links.map do |(direction, status), rows|
          noun = (direction == :outgoing) ? "dependencies" : "incoming references"
          "#{status} #{rows.size} cross-group #{noun}"
        end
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
        "#{delta.positive? ? "grew" : "contracted"} by #{delta.abs} #{unit}#{plural}"
      end

      def method_count_signal(row)
        delta = row[:metrics][:methods][:delta]
        return unless delta&.nonzero?
        delta.positive? ? "method count changed by +#{delta}" : "method count changed by #{delta}"
      end

      def decision_signal(row)
        change = row[:metrics][:max_decisions]
        return unless change[:delta]&.nonzero?
        before, after = row.values_at(:baseline_max_method, :current_max_method)
        if before && after && before.values_at(:path, :name) == after.values_at(:path, :name)
          return "matched method #{method_location(after)} decisions changed from #{change[:before]} to #{change[:after]} (#{"+" if change[:delta].positive?}#{change[:delta]})"
        end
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
