# frozen_string_literal: true

require "json"
require_relative "warning_summary"

module ActiveImpact
  module Presentation
    class PlanFormatter
      MARKDOWN_ESCAPES = {
        "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "|" => "&#124;", "`" => "&#96;",
        "*" => "&#42;", "_" => "&#95;", "[" => "&#91;", "]" => "&#93;", "(" => "&#40;",
        ")" => "&#41;", "#" => "&#35;", "!" => "&#33;", "{" => "&#123;", "}" => "&#125;",
        "+" => "&#43;", "-" => "&#45;", "~" => "&#126;", "\\" => "&#92;",
        "\r" => "&#10;", "\n" => "&#10;"
      }.freeze

      def initialize(changes:, plan:, impact:, verification_scope:, format: "text", json: false, verbose: false, explain: false)
        @changes, @plan, @impact, @scope = changes, plan, impact, verification_scope.to_h
        @format, @json, @verbose, @explain = format, json, verbose, explain
        @warning_summary = WarningSummary.new(changes: changes, impact: impact)
        @warnings = @warning_summary.to_h
      end

      def render
        return JSON.generate(payload) if @json
        (@format == "markdown") ? markdown : text
      end

      private

      def payload
        {base: @changes.base, changed: @changes.paths}.merge(@plan.to_h).merge(@impact)
          .merge(verification_scope: @scope, warning_scope: @warnings)
      end

      def text
        lines = ["Static RSpec plan · no tests run", "Resolved base: #{@changes.base}", "Changed paths: #{@changes.paths.size}"]
        lines << "Affected paths: #{@impact[:affected].size} (includes changed seeds)" if @impact.key?(:affected)
        lines << "Specs: #{@plan.targets.size} selected / #{@plan.eligible_spec_count} eligible (#{share}) · direct #{@plan.direct_targets.size} · additional #{@plan.additional_targets.size}"
        lines << "Overlapping reasons: #{@plan.overlap_count} targets were selected more than once."
        lines.concat(fallback_lines)
        lines << "Unmapped sources: #{@plan.unmapped.size} · unsupported inputs: #{@plan.unsupported.size} · excluded inputs: #{@plan.exclusions.size}"
        lines << "Warnings: #{@warnings[:relevant].size} relevant · #{@warnings[:global].size} global · #{@warnings[:other_count]} other"
        lines.concat(@warning_summary.text_lines(verbose: @verbose))
        lines.concat(shared_change_lines)
        lines.concat(text_scope_limitations)
        lines << "Recommended next step: #{recommendation}"
        lines.concat(details) if @verbose
        lines.concat(explanations) if @explain
        lines.join("\n")
      end

      def fallback_lines
        causes = @plan.fallback_causes.sort_by { |item| [-item[:raw_match_count], item[:source]] }
        lines = ["Fallback causes: #{causes.size} (raw matches and unique contribution are separate)"]
        shown = causes.first(@verbose ? causes.size : 3)
        shown.each do |cause|
          lines << "  #{cause[:source]} → #{cause[:chosen]} · #{cause[:raw_match_count]} raw · #{cause[:unique_contribution]} unique"
        end
        lines << "  #{causes.size - shown.size} more causes; use --verbose or --json for all." if shown.size < causes.size
        lines
      end

      def shared_change_lines
        changes = @verbose ? @scope[:changes] : @scope[:changes].first(3)
        lines = changes.map { |item| "Shared setup · #{item[:path]} · #{item[:certainty]} · #{item[:reason]}" }
        lines << "#{@scope[:changes].size - changes.size} more shared setup changes; use --verbose or --json for all." if changes.size < @scope[:changes].size
        lines
      end

      def details
        [*@changes.paths.map { |path| "Changed · #{path}" }, *@plan.targets.map { |path| "Target · #{path}" },
          *@plan.unmapped.map { |path| "Unmapped · #{path}" }, *@plan.unsupported.map { |path| "Unsupported · #{path}" },
          *@plan.exclusions.map { |item| "Excluded · #{item[:path]} · #{item[:reason]}" },
          *@impact.fetch(:warnings, [])]
      end

      def markdown
        lines = ["# ActiveImpact impact plan", "", "Static selection plan. No test results are included.", "",
          "- Resolved base: `#{escape(@changes.base)}`",
          "- Changed paths: #{@changes.paths.size}"]
        lines << "- Affected paths: #{@impact[:affected].size}; this includes the changed seeds." if @impact.key?(:affected)
        lines << "- Selected specs: #{@plan.targets.size} / #{@plan.eligible_spec_count} eligible (#{share}); direct #{@plan.direct_targets.size}, additional #{@plan.additional_targets.size}."
        lines << "- Overlapping reasons: #{@plan.overlap_count} targets have more than one selection reason."
        lines.concat(markdown_fallbacks)
        lines.concat(markdown_unmapped)
        lines << "- Warnings: #{@warnings[:relevant].size} relevant, #{@warnings[:global].size} global, #{@warnings[:other_count]} outside this change."
        lines.concat(@warning_summary.markdown_lines(verbose: @verbose) { |warning| "- #{escape(warning)}" })
        lines.concat(markdown_context_lines)
        lines.concat(["", "**Recommended next step:** #{escape(recommendation)}"])
        lines.concat(markdown_details) if @verbose
        lines.concat(markdown_explanations) if @explain
        lines.join("\n")
      end

      def markdown_fallbacks
        causes = @plan.fallback_causes.sort_by { |item| [-item[:raw_match_count], item[:source]] }
        lines = ["- Fallback causes: #{causes.size} (raw size can overlap; unique contributions sum without duplicate targets)."]
        shown = causes.first(@verbose ? causes.size : 3)
        shown.each do |item|
          lines << "  - `#{escape(item[:source])}` used `#{escape(item[:chosen])}`: #{item[:raw_match_count]} raw, #{item[:unique_contribution]} unique."
        end
        lines << "  - #{causes.size - shown.size} more causes; use `--verbose` or `--json` for all." if shown.size < causes.size
        lines
      end

      def markdown_unmapped
        lines = ["- Unmapped sources: #{@plan.unmapped.size}; unsupported inputs: #{@plan.unsupported.size}; exclusions: #{@plan.exclusions.size}."]
        shown = @plan.unmapped.first(3)
        shown.each { |path| lines << "  - `#{escape(path)}`" }
        lines << "  - #{@plan.unmapped.size - shown.size} more; use `--verbose` or `--json` for all." if shown.size < @plan.unmapped.size
        lines
      end

      def markdown_explanations
        examples = @verbose ? @plan.explanation_lines : @plan.explanation_lines(limit: 3, path_limit: 8)
        ["", "## Selection evidence", *examples.map { |line| "- #{escape(line)}" },
          "- File-level references and convention matches do not prove runtime execution."]
      end

      def markdown_details
        ["", "## Full path listing", *@changes.paths.map { |path| "- Changed `#{escape(path)}`" },
          *@plan.targets.map { |path| "- Target `#{escape(path)}`" },
          *@plan.unmapped.map { |path| "- Unmapped `#{escape(path)}`" },
          *@plan.unsupported.map { |path| "- Unsupported `#{escape(path)}`" },
          *@plan.exclusions.map { |item| "- Excluded `#{escape(item[:path])}`: #{escape(item[:reason])}" },
          *@plan.fallback_causes.map { |item| "- Fallback `#{escape(item[:source])}` used `#{escape(item[:chosen])}`: #{item[:raw_match_count]} raw, #{item[:unique_contribution]} unique." },
          *@impact.fetch(:warnings, []).map { |warning| "- Warning: #{escape(warning)}" }]
      end

      def markdown_context_lines
        shared = shared_change_lines.map { |line| "- #{escape(line)}" }
        all_limitations = @scope[:limitations]
        shown = @verbose ? all_limitations : all_limitations.first(3)
        limitations = shown.map { |message| "- Scope limitation: #{escape(message)}" }
        limitations << "- #{all_limitations.size - shown.size} more limitations; use `--verbose` or `--json` for all." if shown.size < all_limitations.size
        shared + limitations
      end

      def text_scope_limitations
        all_limitations = @scope[:limitations]
        shown = @verbose ? all_limitations : all_limitations.first(3)
        lines = shown.map { |message| "Scope limitation · #{message}" }
        lines << "#{all_limitations.size - shown.size} more limitations; use --verbose or --json for all." if shown.size < all_limitations.size
        lines
      end

      def recommendation
        return "run the full RSpec suite; focused verification is insufficient because #{scope_reasons.join("; ")}" if @scope[:recommend_full_suite]
        return "run the full RSpec suite; selection reaches at least 80% of 20 or more eligible spec files" if @plan.near_full?
        return "no RSpec target is selected; review unmapped and unsupported paths before deciding what to run" if @plan.targets.empty?
        "review this static plan, then run the selected targets; broader testing depends on the change"
      end

      def explanations
        @verbose ? @plan.explanation_lines : @plan.explanation_lines(limit: 3, path_limit: 8)
      end

      def scope_reasons
        @scope[:reasons].empty? ? ["project setup may affect focused verification"] : @scope[:reasons]
      end

      def share
        "#{(@plan.selected_share * 100).round(1)}%"
      end

      def escape(value)
        value.to_s.each_char.map { |character| MARKDOWN_ESCAPES.fetch(character, character) }.join
      end
    end
  end
end
