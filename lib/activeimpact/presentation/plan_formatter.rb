# frozen_string_literal: true

require "json"
require_relative "warning_summary"
require_relative "summary"
require_relative "plan_summary"
require_relative "plan_explanation"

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

      def initialize(changes:, plan:, impact:, verification_scope:, command: "impact", format: "text", json: false, verbose: false, explain: false, summary: false)
        @changes, @plan, @impact, @scope = changes, plan, impact, verification_scope.to_h
        @command = command
        analysis_complete = !impact.key?(:affected) || impact[:complete]
        @recommendation = plan.recommendation(@scope, analysis_complete: analysis_complete)
        @explanation = PlanExplanation.new(plan)
        @format, @json, @verbose, @explain, @summary = format, json, verbose, explain, summary
        @warning_summary = WarningSummary.new(changes: changes, impact: impact)
        @warnings = @warning_summary.to_h
      end

      def render
        return JSON.generate(@summary ? summary_payload : payload) if @json
        (@format == "markdown") ? markdown : text
      end

      private

      def summary_payload
        PlanSummary.new(changes: @changes, plan: @plan, impact: @impact, scope: @scope,
          warnings: @warnings, recommendation: @recommendation).to_h(explain: @explain)
      end

      def payload
        {base: @changes.base, changed: @changes.paths, **@plan.layout.to_h,
         layout_omissions: @plan.layout.omissions}.merge(@plan.to_h).merge(@impact)
          .merge(verification_scope: @scope, warning_scope: @warnings, recommendation: @recommendation)
      end

      def text
        lines = [text_title, "Base #{@changes.base} · #{@explanation.count_label(@changes.paths.size, "changed path")}", *overview_lines]
        lines.concat(selection_lines)
        lines.concat(input_lines)
        lines.concat(@warning_summary.text_lines(verbose: @verbose))
        lines.concat(shared_change_lines + limitation_lines)
        lines.concat(details) if @verbose
        lines.concat(explanations) if @explain
        lines << "Recommendation: #{recommendation_text}"
        lines.join("\n")
      end

      def text_title
        return "Verification plan · #{impact? ? "caller-aware scope" : "changed files only"} · execution status follows" if @command == "verify"
        return "Change impact · static caller analysis · no tests run" if impact?
        "RSpec plan · changed files only · no tests run"
      end

      def overview_lines
        return impact_overview if impact?
        ["#{@plan.targets.size} of #{@plan.eligible_spec_count} specs selected (#{share})", @explanation.breakdown_line]
      end

      def impact_overview
        additional_paths = (@impact[:affected] - @changes.paths).size
        ["#{@explanation.count_label(@changes.paths.size, "changed path")} + #{
          @explanation.count_label(additional_paths, "additional path")} = #{@explanation.count_label(@impact[:affected].size, "affected path")}",
          "#{@explanation.count_label(@plan.direct_targets.size, "direct spec")} + #{@explanation.count_label(@plan.additional_targets.size, "additional spec")} = #{
           @plan.targets.size} of #{@plan.eligible_spec_count} specs (#{share})", caller_status(additional_paths)]
      end

      def caller_status(additional_paths)
        added = @plan.additional_targets.size
        overlap = @plan.caller_overlap_count
        return "Caller analysis is incomplete; it found #{@explanation.count_label(additional_paths, "additional path")}, #{@explanation.count_label(added, "additional spec")} and #{@explanation.count_label(overlap, "caller-linked spec", "caller-linked specs")} already selected. Missing callers remain possible." unless @impact[:complete]
        return "Caller analysis added #{@explanation.count_label(added, "additional spec")} from #{@explanation.count_label(additional_paths, "additional path")}; #{@explanation.count_label(overlap, "caller-linked spec", "caller-linked specs")} #{(overlap == 1) ? "was" : "were"} already selected." if added.positive? && overlap.positive?
        return "Caller analysis added #{@explanation.count_label(added, "additional spec")} from #{@explanation.count_label(additional_paths, "additional path")}." if added.positive?
        return "#{@explanation.count_label(overlap, "caller-linked spec", "caller-linked specs")} #{(overlap == 1) ? "was" : "were"} already selected; no additional specs were added." if overlap.positive?
        return "Caller analysis found #{@explanation.count_label(additional_paths, "additional path")} but no additional specs." if additional_paths.positive?
        "Caller analysis found no additional paths or specs."
      end

      def selection_lines
        @explanation.selection_lines(impact: impact?, explain: @explain)
      end

      def input_lines
        ["Unmapped sources: #{@plan.unmapped.size} · unsupported inputs: #{@plan.unsupported.size} · unassessed executables: #{@plan.unassessed_paths.size} · excluded inputs: #{@plan.exclusions.size}",
          "Warnings: #{@warnings[:relevant].size} relevant · #{@warnings[:global].size} global · #{@warnings[:other_count]} other"]
      end

      def shared_change_lines
        changes = @verbose ? @scope[:changes] : @scope[:changes].first(3)
        lines = changes.map { |item| "Shared setup · #{item[:path]} · #{item[:certainty]} · #{item[:reason]}" }
        lines << "#{@scope[:changes].size - changes.size} more shared setup changes; use --verbose or --json for all." if changes.size < @scope[:changes].size
        lines
      end

      def limitation_lines
        all = (@scope[:limitations] + @impact.fetch(:limitations, []) + @plan.layout.omissions).uniq
        shown = @verbose ? all : all.first(3)
        lines = shown.map { |message| "Scope limitation · #{message}" }
        lines << "#{all.size - shown.size} more limitations; use --verbose or --json for all." if shown.size < all.size
        lines
      end

      def details
        ["Overlapping reasons: #{@plan.overlap_count} targets were selected more than once.",
          *@plan.fallback_causes.sort_by { |cause| [-cause[:raw_match_count], cause[:source]] }.map do |cause|
            "Fallback · #{cause[:source]} → #{cause[:chosen]} · #{cause[:raw_match_count]} raw · #{cause[:unique_contribution]} unique"
          end,
          *@changes.paths.map { |path| "Changed · #{path}" }, *@plan.targets.map { |path| "Target · #{path}" },
          *@plan.unmapped.map { |path| "Unmapped · #{path}" }, *@plan.unsupported.map { |path| "Unsupported · #{path}" },
          *@plan.exclusions.map { |item| "Excluded · #{item[:path]} · #{item[:reason]}" }, *@impact.fetch(:warnings, [])]
      end

      def explanations
        @explanation.lines(verbose: @verbose)
      end

      def markdown
        lines = ["# Change impact", "", "Static caller analysis; no tests are run.", "",
          *markdown_rows(["Base #{@changes.base} · #{@explanation.count_label(@changes.paths.size, "changed path")}", *overview_lines, *selection_lines,
            *input_lines, *@warning_summary.markdown_lines(verbose: @verbose) { |warning| warning },
            *shared_change_lines, *limitation_lines]),
          "", "**Recommendation:** #{escape(recommendation_text)}"]
        lines.concat(markdown_details) if @verbose
        if @explain
          lines.concat(["", "## Selection evidence", *explanations.map { |line| "- #{escape(line)}" },
            "- File-level references and convention matches do not prove runtime execution."])
        end
        lines.join("\n")
      end

      def markdown_rows(lines)
        lines.map do |line|
          indent = line.start_with?("  ") ? "  " : ""
          "#{indent}- #{escape(line.strip)}"
        end
      end

      def markdown_details
        ["", "## Full path listing", *details.map { |line| "- #{escape(line)}" }]
      end

      def recommendation_text
        codes = @recommendation[:reason_codes]
        case @recommendation[:action]
        when "full_suite"
          reasons = []
          reasons << "Shared setup files changed; see the listed setup reasons." if codes.include?("shared_setup")
          reasons << "Selection reaches at least 80% with 20 or more eligible spec files." if codes.include?("near_full")
          reasons << "Caller analysis has a relevant unresolved reference; review the reported location." if codes.include?("analysis_incomplete")
          execution = (@command == "verify") ? " The selected targets below do not constitute that full run." : ""
          ["Run the full RSpec suite.", *reasons].join(" ") + execution
        when "manual_review"
          "Review the listed inventory gaps and unsupported executable paths before relying on selected specs."
        when "selected_targets"
          (@command == "verify") ? "Review this static plan; verification continues below." : "Review the selected specs and test other affected behavior as needed."
        end
      end

      def impact?
        @impact.key?(:affected)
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
