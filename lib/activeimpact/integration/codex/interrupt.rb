# frozen_string_literal: true

require "timeout"
require "tmpdir"
require_relative "hook_input"
require_relative "task_context"
require_relative "turn_hook"

module ActiveImpact
  module Integration
    module Codex
      class Interrupt
        MAX_RUNTIME = 2

        def initialize(input: $stdin, output: $stdout, env: ENV, temp_root: Dir.tmpdir)
          @input, @env, @temp_root = input, env, temp_root
        end

        def run
          return 0 unless TurnHook.enabled?(@env) && TurnHook.supported_version?(@env)
          payload = HookInput.parse(@input)
          return 0 unless TurnHook.event?(payload, "Interrupt") && TurnHook.implementation_permission?(payload) &&
            TurnHook.valid_identity?(payload)
          Timeout.timeout(MAX_RUNTIME) { record_cancellation(payload) }
        rescue
          0
        end

        private

        def record_cancellation(payload)
          context = TaskContext.new(payload: payload, temp_root: @temp_root)
          return 0 unless context.root
          task = context.state
          if task.read.status == :ready && %i[created exists].include?(task.claim_cancellation)
            context.session.finish_turn(turn_id: payload.fetch("turn_id"))
          end
          0
        end
        private_constant :MAX_RUNTIME
      end
    end
  end
end
