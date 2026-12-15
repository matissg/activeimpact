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
        LEGACY_ACTION_FIELDS = %w[decision evidence_reference id instruction location next_check reason severity].freeze
        ACTION_FIELDS = %w[confidence decision evidence evidence_basis evidence_reference id instruction location next_check reason severity].freeze
        SIZE_EVIDENCE_FIELDS = %w[allowed change_status current_size existing_debt limit previous_excess previous_limit previous_size required_reduction signed_change].freeze
        REFERENCE_EVIDENCE_FIELDS = %w[change_status current_occurrences previous_occurrences].freeze
        REFERENCE_STATUSES = %w[decreased increased introduced no_comparable_baseline unchanged].freeze
        SIZE_STATUSES = %w[ambiguous_baseline first_crossing growth_of_existing_debt improved limit_changed missing_baseline new_definition resolved unchanged].freeze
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
          actions = state["pending_actions"]
          return false unless actions.is_a?(Array)
          return false unless [active, pending].all? { |value| value.nil? || digest?(value) }
          return false unless pending.nil? == actions.empty?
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
          return false unless exact_fields?(action, LEGACY_ACTION_FIELDS) || exact_fields?(action, ACTION_FIELDS)
          reason = CorrectiveFeedbackRule::ACTION_CODES[action["reason"]]
          expected = CorrectiveFeedbackRule::ACTIONS[reason]
          expected && action["instruction"] == expected && valid_action_metadata?(action, reason)
        end

        def self.valid_action_metadata?(action, reason)
          severity = CorrectiveFeedbackRule::SEVERITY_CODES[action["severity"]]
          decision = CorrectiveFeedbackRule::DECISIONS[severity]
          next_checks = CorrectiveFeedbackRule::ALTERNATE_CHECKS.fetch(reason) do
            [CorrectiveFeedbackRule::NEXT_CHECKS[reason]]
          end
          next_check = CorrectiveFeedbackRule::CHECK_CODES[action["next_check"]]
          decision&.to_s == action["decision"] && next_checks&.include?(next_check) &&
            action["id"].is_a?(String) && action["id"].match?(/\Aai-#{Regexp.escape(reason.to_s)}-[0-9a-f]{16}\z/) &&
            (action["evidence_reference"].nil? || digest?(action["evidence_reference"])) &&
            valid_location?(action["location"]) && valid_feedback_evidence?(action, reason)
        end

        def self.valid_feedback_evidence?(action, reason)
          return true unless action.key?("evidence")
          return false unless CorrectiveFeedbackRule::EVIDENCE_BASES.include?(action["evidence_basis"]) &&
            CorrectiveFeedbackRule::CONFIDENCES.include?(action["confidence"])
          evidence = action["evidence"]
          return false unless evidence.is_a?(Hash)
          return valid_size_evidence?(evidence) if %i[size_growth existing_size_debt].include?(reason)
          return valid_reference_evidence?(evidence) if reason == :dynamic_reference
          return valid_duplicate_evidence?(evidence) if reason == :duplicate_method_body
          evidence.empty?
        end

        def self.valid_size_evidence?(evidence)
          values = evidence.slice(*SIZE_EVIDENCE_FIELDS)
          return false unless values.size == evidence.size && %w[current_size limit allowed required_reduction].all? { |key| values.key?(key) }
          return false unless (values.keys - %w[existing_debt change_status]).all? { |key| values[key].instance_of?(Integer) }
          return false if values.key?("existing_debt") && ![true, false].include?(values["existing_debt"])
          SIZE_STATUSES.include?(values["change_status"])
        end

        def self.valid_reference_evidence?(evidence)
          values = evidence.slice(*REFERENCE_EVIDENCE_FIELDS)
          values.size == evidence.size && !values.empty? && values.all? do |key, value|
            (key == "change_status") ? REFERENCE_STATUSES.include?(value) : value.instance_of?(Integer) && value >= 0
          end
        end

        def self.valid_duplicate_evidence?(evidence)
          return false unless exact_fields?(evidence, %w[examples omitted total])
          examples = evidence["examples"]
          evidence.values_at("omitted", "total").all? { |value| value.instance_of?(Integer) && value >= 0 } &&
            examples.is_a?(Array) && examples.size <= 3 && examples.all? { |location| valid_location?(location) }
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

        private_constant :LEGACY_FIELDS, :FIELDS, :LEGACY_ACTION_FIELDS, :ACTION_FIELDS, :SIZE_EVIDENCE_FIELDS,
          :REFERENCE_EVIDENCE_FIELDS, :REFERENCE_STATUSES, :SIZE_STATUSES, :DIGEST, :REVISION, :TTL_SECONDS,
          :MAX_ACTIONS, :MAX_ACTION_BYTES
      end
      private_constant :SessionStateRules
    end
  end
end
