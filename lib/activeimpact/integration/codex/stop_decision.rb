# frozen_string_literal: true

require "digest"

module ActiveImpact
  module Integration
    module Codex
      class StopDecision
        REPEATED = {
          same_failure: "ActiveImpact verified the same blocker after its one correction; hand off to a human.",
          changed_failure: "ActiveImpact verified a different blocker after its one correction; hand off to a human.",
          evidence_unavailable: "ActiveImpact could not verify this task's evidence; no continuation was requested. Hand off to a human."
        }.freeze
        MAX_REASON_BYTES = 4_352

        def initialize(task:, payload:, scope:, attempt:, outcome:, session:)
          @task, @payload, @scope, @attempt, @outcome, @session = task, payload, scope, attempt, outcome, session
        end

        def call
          return handoff(:evidence_unavailable) if inconsistent_retry?
          return terminal_action if @outcome.status == :clear
          return handoff(:evidence_unavailable) if unchanged_after_retry?
          return if @outcome.status == :unchanged
          return if @attempt.status == :ready && !active?
          return continuation if eligible_first_blocker?
          handoff(repeated_reason)
        end

        private

        def inconsistent_retry?
          active? && @attempt.status != :ready && %i[clear unchanged].include?(@outcome.status)
        end

        def unchanged_after_retry?
          @outcome.status == :unchanged && active? && @attempt.status == :ready
        end

        def eligible_first_blocker?
          @outcome.status == :blocker && !active? && @attempt.status == :missing
        end

        def continuation
          return handoff(:evidence_unavailable) unless safe_feedback?
          result = @task.claim_attempt(@outcome.finding_fingerprint)
          return if %i[exists cancelled].include?(result)
          return handoff(:evidence_unavailable) unless result == :created
          issue_continuation
        end

        def issue_continuation
          return terminal_action if suppressed?
          return handoff(:evidence_unavailable) unless suppression_status == :active
          reason = continuation_reason
          return handoff(:evidence_unavailable) if reason.bytesize > MAX_REASON_BYTES
          result = record_pending_actions
          return if result == :superseded
          return handoff(:evidence_unavailable) unless result == :updated
          return terminal_action if suppressed?
          return handoff(:evidence_unavailable) unless suppression_status == :active
          {decision: "block", reason: reason}
        end

        def continuation_reason
          "ActiveImpact verified an actionable implementation blocker. Apply only this corrective feedback, then verify once with --impact --base #{@scope.fetch("base")} --trusted-policy --receipt #{@task.retry_receipt_path}:\n#{JSON.generate(@outcome.feedback)}"
        end

        def record_pending_actions
          @session.record_pending_actions(turn_id: @payload.fetch("turn_id"),
            actions: @outcome.feedback.fetch("actions"))
        end

        def suppression_status
          statuses = [@task.cancellation.status, @task.approval_request.status]
          return :suppressed if statuses.include?(:ready)
          return :active if statuses.all? { |status| status == :missing }
          :unavailable
        end

        def suppressed?
          status = suppression_status
          finish_turn if status == :suppressed
          status == :suppressed
        end

        def terminal_action
          finish_turn
          nil
        end

        def finish_turn
          @session.finish_turn(turn_id: @payload.fetch("turn_id"))
        end

        def safe_feedback?
          feedback = @outcome.feedback
          feedback.is_a?(Hash) && feedback["decision"] == "block" &&
            feedback.fetch("actions").any? do |action|
              %w[size_growth verification_failed].include?(action["reason"]) && action["decision"] == "block"
            end
        end

        def repeated_reason
          return :evidence_unavailable unless @outcome.status == :blocker && @attempt.status == :ready
          (@attempt.state.fetch("finding_fingerprint") == @outcome.finding_fingerprint) ? :same_failure : :changed_failure
        end

        def handoff(reason)
          fingerprint = @outcome.finding_fingerprint || @scope&.fetch("start_identity_digest") ||
            Digest::SHA256.hexdigest("ActiveImpact task scope unavailable")
          result = @task.claim_handoff(fingerprint: fingerprint, reason: reason.to_s)
          finish_turn if %i[created exists].include?(result)
          return unless result == :created
          {systemMessage: REPEATED.fetch(reason)}
        end

        def active?
          @payload.fetch("stop_hook_active")
        end

        private_constant :REPEATED, :MAX_REASON_BYTES
      end
      private_constant :StopDecision
    end
  end
end
