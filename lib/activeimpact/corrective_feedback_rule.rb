# frozen_string_literal: true

module ActiveImpact
  module CorrectiveFeedbackRule
    MAX_ACTIONS = 3
    MAX_BYTES = 4096
    MAX_PATH_BYTES = 240
    EVIDENCE_BASES = %w[measured_definition_delta measured_definition_size static_duplicate_comparison
      unresolved_static_reference static_analysis_warning convention_match_missing
      inventory_gap rule_or_scope_assessment].freeze
    CONFIDENCES = %w[high medium low].freeze
    SEVERITIES = %i[error advisory info].freeze
    SEVERITY_CODES = SEVERITIES.to_h { |severity| [severity.to_s, severity] }.freeze
    DECISIONS = {error: :block, advisory: :review, info: :information}.freeze
    ACTIONS = {
      size_growth: "Remove the added lines or reduce this definition to its allowed size.",
      existing_size_debt: "Keep the existing definition from growing while reducing it when practical.",
      duplicate_method_body: "Review the similar method bodies for genuinely shared behavior.",
      dynamic_reference: "Manually check callers that static analysis cannot resolve.",
      unmapped_source: "Add or run a direct spec for this changed source.",
      analysis_incomplete: "Review incomplete inputs before treating this result as clean.",
      analysis_warning: "Manually review the static analysis warning.",
      analysis_failure: "Retry with a valid explicit base and readable project inputs.",
      missing_verification: "Run the verification required by the current recommendation before accepting this change.",
      verification_failed: "Resolve the reported verification failure and rerun the required check.",
      conflicting_evidence: "Resolve conflicting verification results for the same worktree before accepting this change.",
      manual_review: "Review the changed paths and choose the checks they require."
    }.freeze
    ACTION_CODES = ACTIONS.keys.to_h { |code| [code.to_s, code] }.freeze
    FINDING_CODES = %i[size_growth existing_size_debt duplicate_method_body dynamic_reference unmapped_source
      analysis_incomplete analysis_warning analysis_failure].freeze
    PRIORITY = {
      analysis_failure: 0, verification_failed: 1, size_growth: 2,
      conflicting_evidence: 3, missing_verification: 4, manual_review: 5
    }.freeze
    NEXT_CHECKS = {
      size_growth: :rerun_size_check, existing_size_debt: :review_definition_if_touched,
      duplicate_method_body: :compare_shared_behavior, dynamic_reference: :review_dynamic_callers,
      unmapped_source: :add_or_run_direct_spec, analysis_incomplete: :rerun_with_complete_inputs,
      analysis_warning: :review_warning_context, analysis_failure: :retry_review,
      missing_verification: :run_required_verification, verification_failed: :investigate_failed_check,
      conflicting_evidence: :resolve_conflicting_evidence, manual_review: :review_changed_paths
    }.freeze
    ALTERNATE_CHECKS = {
      missing_verification: %i[run_required_verification run_full_suite run_selected_targets],
      verification_failed: %i[investigate_failed_check investigate_failed_full_suite investigate_failed_verification]
    }.freeze
    CHECKS = (NEXT_CHECKS.values + ALTERNATE_CHECKS.values.flatten).uniq.freeze
    CHECK_CODES = CHECKS.to_h { |check| [check.to_s, check] }.freeze
    VERIFICATION_CHECKS = %i[run_full_suite run_selected_targets investigate_failed_full_suite
      investigate_failed_verification].freeze
    SAFE_ACTION_CODES = {
      "conflicting_evidence" => :conflicting_evidence,
      "receipt_not_passing" => :verification_failed,
      "failed_full_suite" => :verification_failed
    }.freeze
    RECOMMENDATION_CHECKS = {
      "full_suite" => :run_full_suite, "selected_targets" => :run_selected_targets,
      "manual_review" => :review_changed_paths
    }.freeze
  end
  private_constant :CorrectiveFeedbackRule
end
