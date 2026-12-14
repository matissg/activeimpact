# frozen_string_literal: true

require "timeout"
require "tmpdir"
require_relative "hook_input"
require_relative "hook_output"
require_relative "task_context"
require_relative "turn_hook"

module ActiveImpact
  module Integration
    module Codex
      class PermissionRequest
        MAX_RUNTIME = 2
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
          return 0 unless TurnHook.enabled?(@env)
          return fallback(MESSAGES.fetch(:unknown_version)) unless TurnHook.supported_version?(@env)
          payload = HookInput.parse(@input)
          return 0 unless TurnHook.event?(payload, "PermissionRequest")
          return 0 unless TurnHook.implementation_permission?(payload)
          return fallback(MESSAGES.fetch(:invalid_scope)) unless supported_payload?(payload)
          Timeout.timeout(MAX_RUNTIME) { record_request(payload) }
        rescue Timeout::Error
          fallback(MESSAGES.fetch(:timeout))
        rescue
          fallback(MESSAGES.fetch(:unavailable))
        end

        private

        def supported_payload?(payload)
          TurnHook.valid_identity?(payload) && payload["tool_name"].is_a?(String) && payload["tool_name"].valid_encoding?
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

        private_constant :MAX_RUNTIME, :MESSAGES
      end
    end
  end
end
