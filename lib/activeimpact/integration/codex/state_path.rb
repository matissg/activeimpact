# frozen_string_literal: true

require "digest"

module ActiveImpact
  module Integration
    module Codex
      class StatePath
        ROOT = %w[activeimpact codex v1].freeze

        def self.for(project_id:, worktree_id:, scope_id:, namespace:)
          return unless valid_ids?(project_id, worktree_id) && %i[session task].include?(namespace)
          return unless scope_id.is_a?(String)

          parts = ROOT + [project_id, worktree_id]
          parts << "tasks" if namespace == :task
          File.join(*parts, "#{Digest::SHA256.hexdigest(scope_id)}.json")
        end

        def self.valid_ids?(project_id, worktree_id)
          [project_id, worktree_id].all? { |id| id.is_a?(String) && id.match?(/\A[0-9a-f]{64}\z/) }
        end

        private_class_method :valid_ids?
        private_constant :ROOT
      end

      private_constant :StatePath
    end
  end
end
