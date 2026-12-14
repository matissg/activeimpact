# frozen_string_literal: true

require "json"
require "time"
require_relative "../../review"
require_relative "../../corrective_feedback_rule"

module ActiveImpact
  module Integration
    module Codex
      module SessionStateRules
        LEGACY_FIELDS = %w[base created_at expires_at pending_actions policy_digest schema_version session_id_digest start_identity_digest].freeze
        FIELDS = %w[active_turn_digest base created_at expires_at pending_actions pending_turn_digest policy_digest schema_version session_id_digest start_identity_digest].freeze
        ACTION_FIELDS = %w[decision evidence_reference id instruction location next_check reason severity].freeze
        DIGEST = /\A[0-9a-f]{64}\z/
        REVISION = /\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/
        TTL_SECONDS = 12 * 60 * 60
        MAX_ACTIONS = 3
        MAX_ACTION_BYTES = 3_800

        def self.valid?(state, session_digest, now)
          fields_valid?(state) &&
            state["session_id_digest"] == session_digest && state["base"].is_a?(String) && state["base"].match?(REVISION) &&
            ["start_identity_digest", "policy_digest"].all? { |key| digest?(state[key]) } && valid_times?(state, now) &&
            valid_actions?(state["pending_actions"])
        end

        def self.fields_valid?(state)
          return false unless state.is_a?(Hash) && state["schema_version"].instance_of?(Integer)
          return exact_fields?(state, LEGACY_FIELDS) && state["pending_actions"] == [] if state["schema_version"] == 1
          state["schema_version"] == 2 && exact_fields?(state, FIELDS) && valid_turns?(state)
        end

        def self.valid_turns?(state)
          active, pending = state.values_at("active_turn_digest", "pending_turn_digest")
          return false unless [active, pending].all? { |value| value.nil? || digest?(value) }
          return false unless pending.nil? == state["pending_actions"].empty?
          pending.nil? || pending == active
        end

        def self.valid_times?(state, now)
          created = Time.iso8601(state["created_at"])
          expires = Time.iso8601(state["expires_at"])
          expires > created && expires - created <= TTL_SECONDS && created <= now + 60
        rescue ArgumentError, TypeError, NoMethodError
          false
        end

        def self.expires_at(now)
          now + TTL_SECONDS
        end

        def self.digest?(value)
          value.is_a?(String) && value.match?(DIGEST)
        end

        def self.revision?(value)
          value.is_a?(String) && value.match?(REVISION)
        end

        def self.valid_actions?(actions)
          actions.is_a?(Array) && actions.size <= MAX_ACTIONS && JSON.generate(actions).bytesize <= MAX_ACTION_BYTES &&
            actions.all? { |action| valid_action?(action) }
        rescue JSON::GeneratorError
          false
        end

        def self.valid_action?(action)
          return false unless exact_fields?(action, ACTION_FIELDS)
          reason = action["reason"]
          return false unless reason.is_a?(String)
          expected = CorrectiveFeedbackRule::ACTIONS.find { |key, _| key.to_s == reason }&.last ||
            CorrectiveFeedbackRule::INSTRUCTIONS[reason]
          expected && action["instruction"] == expected && valid_action_metadata?(action, reason)
        end

        def self.valid_action_metadata?(action, reason)
          severity = action["severity"]
          decision = {"error" => "block", "advisory" => "review", "info" => "information"}[severity]
          next_checks = CorrectiveFeedbackRule::NEXT_CHECKS.fetch(reason, nil)
          next_checks = verification_checks(reason, next_checks)
          next_checks = [next_checks] if next_checks && !next_checks.is_a?(Array)
          decision == action["decision"] && next_checks&.include?(action["next_check"]) &&
            action["id"].is_a?(String) && action["id"].match?(/\Aai-#{Regexp.escape(reason)}-[0-9a-f]{16}\z/) &&
            (action["evidence_reference"].nil? || digest?(action["evidence_reference"])) && valid_location?(action["location"])
        end

        def self.verification_checks(reason, finding_check)
          cases = {
            "missing_verification" => %w[run_required_verification run_full_suite run_selected_targets],
            "verification_failed" => %w[investigate_failed_check investigate_failed_full_suite investigate_failed_verification]
          }
          cases.fetch(reason) { finding_check }
        end

        def self.valid_location?(location)
          return true if location.nil?
          return false unless location.is_a?(Hash) && (location.keys - %w[path truncated line]).empty?
          return false unless %w[path truncated].all? { |key| location.key?(key) }
          return false if location.key?("line") && (!location["line"].instance_of?(Integer) || !location["line"].positive?)
          path = location["path"]
          return false unless path.is_a?(String) && path.valid_encoding? && path.bytesize <= 240
          return false if path.start_with?("/", "~", "\\") || path.match?(/\A[A-Za-z]:[\\\/]/)
          return false if path.include?("\0") || path.match?(/[[:cntrl:]]/) || path.split(/[\\\/]/).include?("..")
          location["truncated"].equal?(true) || location["truncated"].equal?(false)
        end

        def self.exact_fields?(value, fields)
          value.is_a?(Hash) && value.keys.sort == fields.sort
        end
        private_class_method :exact_fields?

        private_constant :LEGACY_FIELDS, :FIELDS, :ACTION_FIELDS, :DIGEST, :REVISION, :TTL_SECONDS, :MAX_ACTIONS, :MAX_ACTION_BYTES
      end
      private_constant :SessionStateRules
    end
  end
end
