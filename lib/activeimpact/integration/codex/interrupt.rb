# frozen_string_literal: true

require "timeout"
require "tmpdir"
require_relative "hook_input"
require_relative "task_context"

module ActiveImpact
  module Integration
    module Codex
      class Interrupt
        ENABLE_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOKS"
        SCOPE_ENV = "ACTIVEIMPACT_CODEX_STOP_SCOPE"
        VERSION_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION"
        MAX_RUNTIME = 2
        PERMISSION_MODES = %w[acceptEdits].freeze

        def initialize(input: $stdin, output: $stdout, env: ENV, temp_root: Dir.tmpdir)
          @input, @env, @temp_root = input, env, temp_root
        end

        def run
          return 0 unless enabled? && supported_version?
          payload = HookInput.parse(@input)
          return 0 unless supported_event?(payload)
          Timeout.timeout(MAX_RUNTIME) { record_cancellation(payload) }
        rescue
          0
        end

        private

        def enabled?
          @env[ENABLE_ENV] == "1" && @env[SCOPE_ENV] == "implementation"
        end

        def supported_version?
          @env[VERSION_ENV] == "1"
        end

        def supported_event?(payload)
          payload.is_a?(Hash) && payload["hook_event_name"] == "Interrupt" &&
            PERMISSION_MODES.include?(payload["permission_mode"]) &&
            [payload["session_id"], payload["turn_id"]].all? { |id| HookInput.identifier?(id) } &&
            payload["cwd"].is_a?(String) && payload["cwd"].valid_encoding?
        end

        def record_cancellation(payload)
          context = TaskContext.new(payload: payload, temp_root: @temp_root)
          return 0 unless context.root
          task = context.state
          if task.read.status == :ready && %i[created exists].include?(task.claim_cancellation)
            context.session.finish_turn(turn_id: payload.fetch("turn_id"))
          end
          0
        end
        private_constant :ENABLE_ENV, :SCOPE_ENV, :VERSION_ENV, :MAX_RUNTIME, :PERMISSION_MODES
      end
    end
  end
end
