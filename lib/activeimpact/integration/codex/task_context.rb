# frozen_string_literal: true

require_relative "../../changes"
require_relative "../../verification"
require_relative "../../verification/worktree_fingerprint"
require_relative "project_root"
require_relative "task_state"

module ActiveImpact
  module Integration
    module Codex
      class TaskContext
        attr_reader :root, :changes, :state

        def initialize(payload:, temp_root:)
          @root = ProjectRoot.resolve(payload.fetch("cwd"))
          return unless @root
          @changes = Changes.new(root: @root, base: "HEAD")
          @state = task_state(payload, temp_root)
        end

        private

        def task_state(payload, temp_root)
          identity = Verification::WorktreeFingerprint.new(@changes, targets: [], options: {}, policy: nil)
          TaskState.new(root: @root, project_id: identity.project_id, worktree_id: identity.worktree_id,
            session_id: payload.fetch("session_id"), turn_id: payload.fetch("turn_id"), temp_root: temp_root)
        end
      end
      private_constant :TaskContext
    end
  end
end
