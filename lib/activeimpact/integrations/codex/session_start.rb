# frozen_string_literal: true

require "digest"
require "json"
require "open3"
require "tmpdir"
require_relative "../../changes"
require_relative "../../policy"
require_relative "../../verification"
require_relative "session_state"

module ActiveImpact
  module Integrations
    module Codex
      class SessionStart
        ENABLE_ENV = "ACTIVEIMPACT_CODEX_SESSION_HOOKS"
        SOURCES = %w[startup clear fork resume compact].freeze
        PERMISSION_MODES = %w[default acceptEdits plan dontAsk bypassPermissions].freeze
        FRESH_SOURCES = %w[startup clear fork].freeze
        RECOVERY_SOURCES = %w[resume compact].freeze
        MAX_INPUT_BYTES = 65_536
        MAX_CONTEXT_BYTES = 4_096
        private_constant :ENABLE_ENV, :SOURCES, :PERMISSION_MODES, :FRESH_SOURCES, :RECOVERY_SOURCES,
          :MAX_INPUT_BYTES, :MAX_CONTEXT_BYTES

        def initialize(input: $stdin, output: $stdout, env: ENV, temp_root: Dir.tmpdir)
          @input, @output, @env, @temp_root = input, output, env, temp_root
        end

        def run
          return 0 unless enabled?
          payload = read_payload
          return 0 unless supported_payload?(payload)
          return 0 if payload["permission_mode"] == "plan"
          root = project_root(payload.fetch("cwd"))
          return fallback("ActiveImpact session context is available only inside a Git worktree.") unless root
          capture_scope(root, payload)
        rescue ArgumentError, SystemCallError, JSON::GeneratorError
          fallback("ActiveImpact session context is unavailable; no baseline was replaced.")
        end

        private

        def enabled?
          @env[ENABLE_ENV] == "1"
        end

        def read_payload
          input = @input.read(MAX_INPUT_BYTES + 1)
          return unless input.is_a?(String) && input.bytesize <= MAX_INPUT_BYTES
          JSON.parse(input, max_nesting: 12)
        rescue JSON::ParserError, EncodingError
          nil
        end

        def supported_payload?(payload)
          payload.is_a?(Hash) && payload["hook_event_name"] == "SessionStart" && SOURCES.include?(payload["source"]) &&
            PERMISSION_MODES.include?(payload["permission_mode"]) &&
            payload["session_id"].is_a?(String) && payload["session_id"].bytesize.between?(1, 256) &&
            payload["cwd"].is_a?(String) && payload["cwd"].valid_encoding?
        end

        def project_root(cwd)
          directory = File.realpath(cwd)
          root, _error, status = Open3.capture3("git", "-C", directory, "rev-parse", "--show-toplevel")
          File.realpath(root.strip) if status.success? && !root.empty?
        end

        def capture_scope(root, payload)
          base = FRESH_SOURCES.include?(payload.fetch("source")) ? @env["ACTIVEIMPACT_BASE"] : "HEAD"
          changes = Changes.new(root: root, base: base)
          index = Verification::WorktreeFingerprint.new(changes, targets: [], options: {}, policy: nil)
          state = session_state(root, index, payload.fetch("session_id"))
          return recover(state) if RECOVERY_SOURCES.include?(payload.fetch("source"))
          capture_start(state, changes, payload.fetch("session_id"))
        end

        def session_state(root, index, session_id)
          SessionState.new(root: root, project_id: index.project_id, worktree_id: index.worktree_id,
            session_id: session_id, temp_root: @temp_root)
        end

        def capture_start(state, changes, session_id)
          existing = state.read
          return fallback_state(existing.status) unless %i[missing expired ready].include?(existing.status)
          return 0 if existing.status == :ready
          policy = Policy.new(changes)
          fingerprint = worktree_fingerprint(changes, policy)
          observation = fingerprint.capture
          return fallback("ActiveImpact could not capture a complete session baseline.") unless observation.complete
          create_state(state, changes.base, observation.identity_digest, policy_digest(policy))
        end

        def worktree_fingerprint(changes, policy)
          details = policy_details(policy).merge(source: "worktree")
          Verification::WorktreeFingerprint.new(changes, targets: [], options: {codex_session_start: 1}, policy: details)
        end

        def policy_digest(policy)
          Digest::SHA256.hexdigest(JSON.generate(policy_details(policy)))
        end

        def policy_details(policy)
          {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
           limits: policy.limits, uncertain_references: policy.uncertain_references}
        end

        def create_state(state, base, identity, policy)
          return 0 if state.create(base: base, identity_digest: identity, policy_digest: policy) == :created
          result = state.read
          return 0 if result.status == :ready
          fallback_state(result.status)
        end

        def recover(state)
          result = state.read
          return fallback_state(result.status) unless result.status == :ready
          output_actions(result.state.fetch("pending_actions"))
        end

        def output_actions(actions)
          return 0 if actions.empty?
          context = "ActiveImpact pending actions from the original session baseline:\n#{JSON.generate(actions)}"
          return fallback("ActiveImpact pending actions exceed the session context limit.") if context.bytesize > MAX_CONTEXT_BYTES
          write_output(hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: context})
        end

        def fallback_state(status)
          message = (status == :missing || status == :expired) ?
            "ActiveImpact session state is missing or expired; the original baseline was not replaced." :
            "ActiveImpact session state is unavailable or corrupt; the original baseline was not replaced."
          fallback(message)
        end

        def fallback(message)
          write_output(systemMessage: message)
        end

        def write_output(value)
          @output.write(JSON.generate(value))
          @output.write("\n")
          @output.flush
          0
        end
      end
    end
  end
end
