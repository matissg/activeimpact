# frozen_string_literal: true

require_relative "plan_explanation"

module ActiveImpact
  module Presentation
    class PlanSummary
      def initialize(changes:, plan:, impact:, scope:, warnings:, recommendation:)
        @changes, @plan, @impact, @scope = changes, plan, impact, scope
        @warnings, @recommendation = warnings, recommendation
      end

      def to_h(explain:)
        fields = @plan.counts.merge(base: @changes.base, recommendation: @recommendation,
          changed_count: @changes.paths.size, changed: Summary.rows(@changes.paths),
          **@plan.layout.to_h, layout_omissions: Summary.rows(@plan.layout.omissions),
          verification_scope: verification_scope, warning_scope: warning_scope,
          targets: PlanExplanation.new(@plan).to_h(include_paths: explain), unmapped: Summary.rows(@plan.unmapped),
          unsupported: Summary.rows(@plan.unsupported), exclusions: Summary.rows(@plan.exclusions),
          unassessed_paths: Summary.rows(@plan.unassessed_paths),
          fallback_causes: Summary.rows(@plan.fallback_causes.sort_by { |item| [-item[:raw_match_count], item[:source]] }))
        fields.merge!(impact_fields) if @impact.key?(:affected)
        Summary.payload(@impact.key?(:affected) ? "impact" : "plan", fields)
      end

      private

      def verification_scope
        {recommend_full_suite: @scope[:recommend_full_suite],
         changes: Summary.rows(@scope[:changes]), limitations: Summary.rows(@scope[:limitations])}
      end

      def warning_scope
        {other_count: @warnings[:other_count],
         relevant: Summary.rows(@warnings[:relevant]) { |row| Summary.diagnostic(row) },
         global: Summary.rows(@warnings[:global]) { |row| Summary.diagnostic(row) }}
      end

      def impact_fields
        {affected_count: @impact[:affected].size, affected: Summary.rows(@impact[:affected]),
         complete: @impact[:complete], index_complete: @impact[:index_complete], limitations: Summary.rows(@impact[:limitations]),
         warning_count: @impact[:warnings].size, edge_count: @impact[:edges].size}
      end
    end
  end
end
