# frozen_string_literal: true

require_relative "summary"

module ActiveImpact
  module Presentation
    class PlanExplanation
      def initialize(plan)
        @plan = plan
      end

      def lines(verbose:)
        targets = verbose ? @plan.targets : @plan.explanation_targets(3)
        targets.flat_map { |target| target_lines(target, verbose: verbose) }
      end

      def to_h(include_paths:)
        examples = @plan.explanation_targets(Summary::ROW_LIMIT).map { |target| example(target, include_paths: include_paths) }
        {total: @plan.targets.size, omitted: @plan.targets.size - examples.size, examples: examples}
      end

      private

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
