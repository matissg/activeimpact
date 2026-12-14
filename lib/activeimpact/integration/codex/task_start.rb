# frozen_string_literal: true

require "timeout"
require "tmpdir"
require_relative "../../policy"
require_relative "../../verification"
require_relative "../../verification/worktree_fingerprint"
require_relative "hook_input"
require_relative "hook_output"
require_relative "task_context"
require_relative "task_state"

module ActiveImpact
  module Integration
    module Codex
      class TaskStart
        ENABLE_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOKS"
        SCOPE_ENV = "ACTIVEIMPACT_CODEX_STOP_SCOPE"
        VERSION_ENV = "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION"
        MAX_CONTEXT_BYTES = 1_200
        MAX_RUNTIME = 2
        PERMISSION_MODES = %w[acceptEdits].freeze
        FALLBACK = "ActiveImpact task scope is unavailable; automatic continuation is disabled for this turn."

        def initialize(input: $stdin, output: $stdout, env: ENV, temp_root: Dir.tmpdir)
          @input, @output, @env, @temp_root = input, output, env, temp_root
        end

        def run
          return 0 unless enabled?
          return fallback("ActiveImpact hook version is unknown; no task scope was recorded.") unless supported_version?
          payload = HookInput.parse(@input)
          return 0 unless payload.is_a?(Hash) && payload["hook_event_name"] == "UserPromptSubmit"
          return 0 unless PERMISSION_MODES.include?(payload["permission_mode"])
          return fallback(FALLBACK) unless supported_payload?(payload)
          Timeout.timeout(MAX_RUNTIME) { capture_task(payload) }
        rescue Timeout::Error
          fallback("ActiveImpact task scope timed out; automatic continuation is disabled for this turn.")
        rescue ArgumentError, EncodingError, JSON::GeneratorError, SystemCallError
          fallback(FALLBACK)
        end

        private

        def enabled?
          @env[ENABLE_ENV] == "1" && @env[SCOPE_ENV] == "implementation"
        end

        def supported_version?
          @env[VERSION_ENV] == "1"
        end

        def supported_payload?(payload)
          PERMISSION_MODES.include?(payload["permission_mode"]) && HookInput.identifier?(payload["session_id"]) &&
            HookInput.identifier?(payload["turn_id"]) && payload["cwd"].is_a?(String) && payload["cwd"].valid_encoding?
        end

        def capture_task(payload)
          context = TaskContext.new(payload: payload, temp_root: @temp_root)
          root = context.root
          return fallback(FALLBACK) unless root
          changes, state = context.changes, context.state
          context.session.activate_turn(turn_id: payload.fetch("turn_id"))
          existing = state.read
          return write_context(state, existing.state.fetch("base")) if existing.status == :ready
          return fallback(FALLBACK) unless existing.status == :missing && changes.paths.empty?
          policy = Policy.new(changes, trusted: true)
          record_task(root, changes, policy, state)
        end

        def record_task(root, changes, policy, state)
          fingerprint = Verification::WorktreeFingerprint.new(changes, targets: [], options: {codex_task_start: 1},
            policy: TaskState.policy_details(policy))
          observation = fingerprint.capture
          return fallback(FALLBACK) unless observation.complete
          result = state.create(base: changes.current_head, identity_digest: observation.identity_digest,
            policy_digest: TaskState.policy_digest(policy))
          return write_context(state, changes.current_head) if result == :created
          return existing_context(state) if result == :exists
          fallback(FALLBACK)
        end

        def existing_context(state)
          result = state.read
          return fallback(FALLBACK) unless result.status == :ready
          write_context(state, result.state.fetch("base"))
        end

        def write_context(state, base)
          receipt = state.receipt_path
          return fallback(FALLBACK) unless receipt
          context = "ActiveImpact implementation scope is limited to this turn. Run verify with --impact --base #{base} --trusted-policy --receipt #{receipt}"
          return fallback(FALLBACK) unless safe_context?(context)
          HookOutput.write(@output, {hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: context}})
        end

        def safe_context?(context)
          context.bytesize <= MAX_CONTEXT_BYTES && context.valid_encoding? && context.match?(/\A[\w .:\/-]+\z/)
        end

        def fallback(message)
          HookOutput.write(@output, {systemMessage: message})
        end

        private_constant :ENABLE_ENV, :SCOPE_ENV, :VERSION_ENV, :MAX_CONTEXT_BYTES,
          :MAX_RUNTIME, :PERMISSION_MODES, :FALLBACK
      end
    end
  end
end
