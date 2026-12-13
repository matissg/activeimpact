# frozen_string_literal: true

module ActiveImpact
  module CorrectiveFeedbackRules
    MAX_ACTIONS = 3
    MAX_BYTES = 4096
    MAX_PATH_BYTES = 240
    ACTION_CODES = ::ActiveImpact::Review::ACTIONS.keys.map(&:to_s).freeze
    PRIORITY = {
      "analysis_failure" => 0, "verification_failed" => 1, "size_growth" => 2,
      "conflicting_evidence" => 3, "missing_verification" => 4, "manual_review" => 5
    }.freeze
    NEXT_CHECKS = {
      "size_growth" => "rerun_size_check", "existing_size_debt" => "review_definition_if_touched",
      "duplicate_method_body" => "compare_shared_behavior", "dynamic_reference" => "review_dynamic_callers",
      "unmapped_source" => "add_or_run_direct_spec", "analysis_incomplete" => "rerun_with_complete_inputs",
      "analysis_warning" => "review_warning_context", "analysis_failure" => "retry_review",
      "missing_verification" => "run_required_verification", "verification_failed" => "investigate_failed_check",
      "conflicting_evidence" => "resolve_conflicting_evidence", "manual_review" => "review_changed_paths"
    }.freeze
    INSTRUCTIONS = {
      "missing_verification" => "Run the verification required by the current recommendation before accepting this change.",
      "verification_failed" => "Resolve the reported verification failure and rerun the required check.",
      "conflicting_evidence" => "Resolve conflicting verification results for the same worktree before accepting this change.",
      "manual_review" => "Review the changed paths and choose the checks they require."
    }.freeze
    VERIFICATION_CHECKS = {
      "run_full_suite" => "run_full_suite", "run_selected_targets" => "run_selected_targets",
      "investigate_failed_full_suite" => "investigate_failed_full_suite",
      "investigate_failed_verification" => "investigate_failed_verification"
    }.freeze
  end
  private_constant :CorrectiveFeedbackRules
end
