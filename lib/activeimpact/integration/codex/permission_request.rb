# frozen_string_literal: true

require "timeout"
require "tmpdir"
require_relative "hook_input"
require_relative "hook_output"
require_relative "task_context"

module ActiveImpact
  module Integration
    module Codex
      class PermissionRequest
        ENABLE_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOKS"
        SCOPE_ENV = "ACTIVEIMPACT_CODEX_STOP_SCOPE"
        VERSION_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION"
        MAX_RUNTIME = 2
        PERMISSION_MODES = %w[acceptEdits].freeze
        MESSAGES = {
          unknown_version: "ActiveImpact permission hook version is unknown; approval tracking is unavailable.",
          invalid_scope: "ActiveImpact cannot verify this permission request's scope; review this turn manually.",
          unavailable: "ActiveImpact could not record this permission request; review this turn manually.",
          timeout: "ActiveImpact permission tracking timed out; review this turn manually."
        }.freeze

        def initialize(input: $stdin, output: $stdout, env: ENV, temp_root: Dir.tmpdir)
          @input, @output, @env, @temp_root = input, output, env, temp_root
        end

        def run
          return 0 unless enabled?
          return fallback(MESSAGES.fetch(:unknown_version)) unless supported_version?
          payload = HookInput.parse(@input)
          return 0 unless payload.is_a?(Hash) && payload["hook_event_name"] == "PermissionRequest"
          return 0 unless PERMISSION_MODES.include?(payload["permission_mode"])
          return fallback(MESSAGES.fetch(:invalid_scope)) unless supported_payload?(payload)
          Timeout.timeout(MAX_RUNTIME) { record_request(payload) }
        rescue Timeout::Error
          fallback(MESSAGES.fetch(:timeout))
        rescue
          fallback(MESSAGES.fetch(:unavailable))
        end

        private

        def enabled?
          @env[ENABLE_ENV] == "1" && @env[SCOPE_ENV] == "implementation"
        end

        def supported_version?
          @env[VERSION_ENV] == "1"
        end

        def supported_payload?(payload)
          PERMISSION_MODES.include?(payload["permission_mode"]) &&
            [payload["session_id"], payload["turn_id"]].all? { |id| HookInput.identifier?(id) } &&
            payload["tool_name"].is_a?(String) && payload["tool_name"].valid_encoding? &&
            payload["cwd"].is_a?(String) && payload["cwd"].valid_encoding?
        end

        def record_request(payload)
          context = TaskContext.new(payload: payload, temp_root: @temp_root)
          return fallback(MESSAGES.fetch(:invalid_scope)) unless context.root
          task = context.state
          return fallback(MESSAGES.fetch(:unavailable)) unless task.read.status == :ready
          result = task.claim_approval_request
          if %i[created exists].include?(result)
            context.session.finish_turn(turn_id: payload.fetch("turn_id"))
            return HookOutput.write(@output, nil)
          end
          fallback(MESSAGES.fetch(:unavailable))
        end

        def fallback(message)
          HookOutput.write(@output, {systemMessage: message})
        end

        private_constant :ENABLE_ENV, :SCOPE_ENV, :VERSION_ENV, :MAX_RUNTIME,
          :PERMISSION_MODES, :MESSAGES
      end
    end
  end
end
