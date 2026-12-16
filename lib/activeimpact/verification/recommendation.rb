# frozen_string_literal: true

module ActiveImpact
  class Verification::Recommendation
    def self.build(plan, scope, analysis_complete: true)
      reasons = reasons_for(plan, scope, analysis_complete)
      {action: action_for(plan, scope, reasons), reason_codes: reasons}
    end

    def self.reasons_for(plan, scope, analysis_complete)
      reasons = []
      reasons << "shared_setup" if scope[:recommend_full_suite]
      reasons << "near_full" if plan.near_full?
      reasons << "layout_incomplete" if plan.layout.omissions.any?
      reasons << "unmapped_sources" if plan.unmapped.any?
      reasons << "unsupported_executable" if plan.unassessed_paths.any?
      reasons << "analysis_incomplete" unless analysis_complete
      reasons << "no_targets" if plan.targets.empty?
      reasons
    end
    private_class_method :reasons_for

    def self.action_for(plan, scope, reasons)
      return "full_suite" if scope[:recommend_full_suite] || plan.near_full?
      return "manual_review" if (reasons & %w[layout_incomplete unmapped_sources unsupported_executable analysis_incomplete]).any? ||
        plan.targets.empty?
      "selected_targets"
    end
    private_class_method :action_for
  end
end
