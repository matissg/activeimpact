# frozen_string_literal: true

require_relative "summary"

module ActiveImpact
  module Presentation
    class PlanExplanation
      def initialize(plan)
        @plan = plan
      end

      def lines(verbose:)
        targets = verbose ? @plan.targets : explanation_targets(3)
        lines = targets.flat_map { |target| target_lines(target, verbose: verbose) }
        omitted = @plan.targets.size - targets.size
        lines << "#{omitted} more selected spec explanations omitted; use --verbose or --json for all." if omitted.positive? && !verbose
        lines
      end

      def lines_for(target, verbose:)
        target_lines(target, verbose: verbose)
      end

      def additional_preview_lines
        return [] if @plan.additional_targets.empty?
        lines = lines_for(@plan.additional_targets.first, verbose: false)
        omitted = @plan.additional_targets.size - 1
        lines << "#{omitted} more additional specs omitted; use --explain, --verbose or full --json for all." if omitted.positive?
        lines
      end

      def selection_lines(impact:, explain:)
        return impact_selection_lines(explain: explain) if impact
        plan_selection_lines
      end

      def breakdown_line
        breakdown = @plan.direct_breakdown
        [count_label(breakdown[:changed], "changed spec"),
          count_label(breakdown[:exact], "further exact match", "further exact matches"),
          count_label(breakdown[:fallback], "fallback-only spec")].join(" · ")
      end

      def count_label(count, singular, plural = "#{singular}s")
        "#{count} #{(count == 1) ? singular : plural}"
      end

      def to_h(include_paths:)
        examples = explanation_targets(Summary::ROW_LIMIT).map { |target| example(target, include_paths: include_paths) }
        {total: @plan.targets.size, omitted: @plan.targets.size - examples.size, examples: examples}
      end

      private

      def explanation_targets(limit)
        representative = [@plan.direct_targets.to_a.min, @plan.additional_targets.first].compact
        (representative + @plan.targets).uniq.first(limit)
      end

      def impact_selection_lines(explain:)
        lines = explain ? [] : additional_preview_lines
        if @plan.additional_targets.any?
          unless explain
            omitted = @plan.targets.size - 1
            lines << "#{omitted} other selected target paths omitted; use --verbose or full --json for all." if omitted.positive?
          end
        elsif @plan.targets.size <= 5 && @plan.targets.any?
          lines.concat(["Selected specs:", *@plan.targets.map { |path| "  #{path}" }])
        end
        large_impact_selection_lines(lines)
      end

      def plan_selection_lines
        return ["No spec target is selected."] if @plan.targets.empty?
        return ["Selected specs:", *@plan.targets.map { |path| "  #{path}" }] if @plan.targets.size <= 5
        fallback = fallback_example
        if fallback
          return [fallback_summary(fallback),
            "#{@plan.targets.size} selected target paths omitted; use --verbose or full --json for all."]
        end
        ["Example selected spec: #{@plan.targets.first}.", "#{@plan.targets.size - 1} more target paths omitted; use --verbose or full --json for all."]
      end

      def large_impact_selection_lines(lines)
        return lines unless @plan.targets.size > 5
        fallback = fallback_example
        if fallback
          lines << fallback_summary(fallback)
          lines << "#{@plan.targets.size} selected target paths omitted; use --verbose or full --json for all." unless @plan.additional_targets.any?
        elsif @plan.additional_targets.empty?
          lines << "Example selected spec: #{@plan.targets.first}."
          lines << "#{@plan.targets.size - 1} more target paths omitted; use --verbose or full --json for all."
        end
        lines
      end

      def fallback_summary(fallback)
        "Broad fallback: #{fallback[:source]} → #{fallback[:chosen]} (#{count_label(fallback[:raw_match_count], "spec match", "spec matches")})."
      end

      def fallback_example
        @plan.fallback_causes.select { |cause| cause[:origin] == "direct_change" }
          .min_by { |cause| [-cause[:raw_match_count], cause[:source]] }
      end

      def example(target, include_paths:)
        reasons = @plan.reasons_for(target)
        caller = @plan.explanation_for(reasons) if include_paths
        result = {target: target, selection: @plan.direct_targets.include?(target) ? "direct" : "additional",
                  reasons: Summary.rows(reasons)}
        if caller
          reason, links = caller
          result[:caller_path] = {reason: reason, links: Summary.rows(links, limit: Summary::LINK_LIMIT) { |edge| Summary.reference(edge) }}
        end
        result
      end

      def target_lines(target, verbose:)
        reasons = verbose ? @plan.selection_evidence.fetch(target) : @plan.reasons_for(target)
        direct = reasons.select { |row| row[:origin] == "direct_change" }
        direct = direct.first(1) unless verbose
        lines = direct.map { |row| "#{target}: direct target for #{row[:source]} by #{match_label(row)}." }
        caller = @plan.explanation_for(reasons)
        lines.concat(caller_lines(target, caller, verbose: verbose)) if caller
        lines
      end

      def caller_lines(target, caller, verbose:)
        reason, path = caller
        selection = @plan.direct_targets.include?(target) ? "direct target also selected" : "additional target"
        visible = verbose ? path : path.first(Summary::LINK_LIMIT)
        lines = ["#{target}: #{selection} via #{reason[:source]} (#{match_label(reason)}).", *visible.map { |edge| edge_line(edge) }]
        lines << "  #{path.size - visible.size} caller links toward the changed seed omitted; use --verbose or --json for the full predecessor map." if visible.size < path.size
        lines << "File-level path does not prove runtime execution."
      end

      def edge_line(edge)
        line = edge[:line] ? ":#{edge[:line]}" : " (location unavailable)"
        flags = [edge[:kind], edge[:detail], ("historical" if edge[:historical])].compact
        "  #{edge[:source]}#{line} --#{flags.join(" / ")}→ #{edge[:target]}"
      end

      def match_label(reason)
        case reason[:match]
        when "direct_spec" then (reason[:origin] == "direct_change") ? "changed spec" : "caller spec"
        when "exact" then "exact spec convention"
        when "fallback" then "directory fallback"
        end
      end
    end
  end
end
