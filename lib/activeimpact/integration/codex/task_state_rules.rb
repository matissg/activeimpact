# frozen_string_literal: true

require_relative "session_state_rules"

module ActiveImpact
  module Integration
    module Codex
      class TaskStateRules
        SCOPE_FIELDS = %w[base created_at expires_at policy_digest schema_version session_id_digest start_identity_digest task_id_digest].freeze
        ATTEMPT_FIELDS = %w[attempt_count created_at expires_at finding_fingerprint schema_version session_id_digest task_id_digest].freeze
        HANDOFF_FIELDS = %w[created_at expires_at finding_fingerprint reason schema_version session_id_digest task_id_digest].freeze
        CANCELLATION_FIELDS = %w[created_at expires_at schema_version session_id_digest task_id_digest].freeze
        HANDOFF_REASONS = %w[changed_failure same_failure evidence_unavailable scope_unavailable].freeze

        def self.valid_scope?(state, session_digest, task_digest, now)
          exact_fields?(state, SCOPE_FIELDS) && state["schema_version"] == 1 &&
            state["session_id_digest"] == session_digest && state["task_id_digest"] == task_digest &&
            SessionStateRules.revision?(state["base"]) && digest_fields?(state, %w[start_identity_digest policy_digest]) &&
            SessionStateRules.valid_times?(state, now)
        end

        def self.valid_attempt?(state, session_digest, task_digest, now)
          exact_fields?(state, ATTEMPT_FIELDS) && state["schema_version"] == 1 &&
            state["session_id_digest"] == session_digest && state["task_id_digest"] == task_digest &&
            state["attempt_count"].instance_of?(Integer) && state["attempt_count"] == 1 &&
            SessionStateRules.digest?(state["finding_fingerprint"]) &&
            SessionStateRules.valid_times?(state, now)
        end

        def self.valid_handoff?(state, session_digest, task_digest, now)
          exact_fields?(state, HANDOFF_FIELDS) && state["schema_version"] == 1 &&
            state["session_id_digest"] == session_digest && state["task_id_digest"] == task_digest &&
            SessionStateRules.digest?(state["finding_fingerprint"]) && HANDOFF_REASONS.include?(state["reason"]) &&
            SessionStateRules.valid_times?(state, now)
        end

        def self.valid_cancellation?(state, session_digest, task_digest, now)
          exact_fields?(state, CANCELLATION_FIELDS) && state["schema_version"] == 1 &&
            state["session_id_digest"] == session_digest && state["task_id_digest"] == task_digest &&
            SessionStateRules.valid_times?(state, now)
        end

        def self.exact_fields?(state, fields)
          state.is_a?(Hash) && state.keys.sort == fields.sort && state["schema_version"].instance_of?(Integer)
        end
        private_class_method :exact_fields?

        def self.digest_fields?(state, keys)
          keys.all? { |key| SessionStateRules.digest?(state[key]) }
        end
        private_class_method :digest_fields?

        private_constant :SCOPE_FIELDS, :ATTEMPT_FIELDS, :HANDOFF_FIELDS, :CANCELLATION_FIELDS, :HANDOFF_REASONS
      end
      private_constant :TaskStateRules
    end
  end
end
