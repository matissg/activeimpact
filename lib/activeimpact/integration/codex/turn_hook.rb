# frozen_string_literal: true

require_relative "hook_input"

module ActiveImpact
  module Integration
    module Codex
      module TurnHook
        ENABLE_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOKS"
        SCOPE_ENV = "ACTIVEIMPACT_CODEX_STOP_SCOPE"
        VERSION_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION"
        PERMISSION_MODE = "acceptEdits"

        def self.enabled?(env)
          env[ENABLE_ENV] == "1" && env[SCOPE_ENV] == "implementation"
        end

        def self.supported_version?(env)
          env[VERSION_ENV] == "1"
        end

        def self.event?(payload, name)
          payload.is_a?(Hash) && payload["hook_event_name"] == name
        end

        def self.implementation_permission?(payload)
          payload["permission_mode"] == PERMISSION_MODE
        end

        def self.valid_identity?(payload)
          payload.is_a?(Hash) &&
            [payload["session_id"], payload["turn_id"]].all? { |id| HookInput.identifier?(id) } &&
            payload["cwd"].is_a?(String) && payload["cwd"].valid_encoding?
        end

        private_constant :ENABLE_ENV, :SCOPE_ENV, :VERSION_ENV, :PERMISSION_MODE
      end

      private_constant :TurnHook
    end
  end
end
