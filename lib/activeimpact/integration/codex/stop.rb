# frozen_string_literal: true

require "timeout"
require "tmpdir"
require_relative "hook_input"
require_relative "hook_output"
require_relative "task_context"
require_relative "task_state"
require_relative "stop_assessment"
require_relative "stop_decision"

module ActiveImpact
  module Integration
    module Codex
      class Stop
        ENABLE_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOKS"
        SCOPE_ENV = "ACTIVEIMPACT_CODEX_STOP_SCOPE"
        VERSION_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION"
        MAX_RUNTIME = 2.5
        PERMISSION_MODES = %w[acceptEdits].freeze
        MESSAGES = {
          unknown_version: "ActiveImpact Stop hook version is unknown; no continuation was requested.",
          invalid_scope: "ActiveImpact cannot verify this implementation turn's scope; no continuation was requested.",
          unavailable: "ActiveImpact task evidence is unavailable or corrupt; no continuation was requested.",
          timeout: "ActiveImpact Stop assessment timed out; no continuation was requested."
        }.freeze

        def initialize(input: $stdin, output: $stdout, env: ENV, temp_root: Dir.tmpdir)
          @input, @output, @env, @temp_root = input, output, env, temp_root
        end

        def run
          return 0 unless enabled?
          return fallback(MESSAGES.fetch(:unknown_version)) unless supported_version?
          payload = HookInput.parse(@input)
          return 0 unless payload.is_a?(Hash) && payload["hook_event_name"] == "Stop"
          return 0 unless PERMISSION_MODES.include?(payload["permission_mode"])
          return fallback(MESSAGES.fetch(:invalid_scope)) unless supported_payload?(payload)
          Timeout.timeout(MAX_RUNTIME) { process(payload) }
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
            [true, false].include?(payload["stop_hook_active"]) &&
            payload["cwd"].is_a?(String) && payload["cwd"].valid_encoding?
        end

        def process(payload)
          context = TaskContext.new(payload: payload, temp_root: @temp_root)
          root = context.root
          return fallback(MESSAGES.fetch(:invalid_scope)) unless root
          task = context.state
          cancellation = task.cancellation
          return finish_turn(context.session, payload) if cancellation.status == :ready
          return fallback(MESSAGES.fetch(:unavailable)) unless cancellation.status == :missing
          approval = task.approval_request
          return finish_turn(context.session, payload) if approval.status == :ready
          return fallback(MESSAGES.fetch(:unavailable)) unless approval.status == :missing
          handoff = task.handoff
          return finish_turn(context.session, payload) if handoff.status == :ready
          return fallback(MESSAGES.fetch(:unavailable)) unless handoff.status == :missing
          assess_task(task, payload, root, context.session)
        end

        def finish_turn(session, payload)
          session.finish_turn(turn_id: payload.fetch("turn_id"))
          HookOutput.write(@output, nil)
        end

        def assess_task(task, payload, root, session)
          scope = task.read
          return fallback(MESSAGES.fetch(:unavailable)) unless scope.status == :ready
          attempt = task.attempt
          return fallback(MESSAGES.fetch(:unavailable)) unless %i[ready missing].include?(attempt.status)
          receipt = (attempt.status == :ready) ? task.retry_receipt_path : task.receipt_path
          outcome = StopAssessment.new(root: root, scope: scope.state, receipt_path: receipt).call
          decision = StopDecision.new(task: task, payload: payload, scope: scope.state,
            attempt: attempt, outcome: outcome, session: session).call
          HookOutput.write(@output, decision)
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
