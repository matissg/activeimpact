# frozen_string_literal: true

require "digest"
require "json"
require "time"
require "tmpdir"
require_relative "session_state_rules"
require_relative "private_state_file"

module ActiveImpact
  module Integration
    module Codex
      class SessionState
        Result = Data.define(:status, :state)

        attr_reader :path

        def initialize(root:, project_id:, worktree_id:, session_id:, temp_root: Dir.tmpdir, clock: -> { Time.now.utc })
          @clock = clock
          @session_digest = Digest::SHA256.hexdigest(session_id)
          @file = PrivateStateFile.new(root: root, project_id: project_id, worktree_id: worktree_id,
            scope_id: session_id, temp_root: temp_root, namespace: :session)
          @path = @file.path
        end

        def create(base:, identity_digest:, policy_digest:)
          return :unavailable unless valid_baseline?(base, identity_digest, policy_digest)
          now = @clock.call.utc
          state = {schema_version: 1, session_id_digest: @session_digest, base: base,
                   start_identity_digest: identity_digest, policy_digest: policy_digest,
                   created_at: now.iso8601(6), expires_at: SessionStateRules.expires_at(now).iso8601(6), pending_actions: []}
          @file.create(state)
        rescue JSON::GeneratorError, SystemCallError
          :unavailable
        end

        def read
          record = @file.read
          return Result.new(record.status, nil) unless record.status == :ready
          return Result.new(:corrupt, nil) unless valid_state?(record.state)
          return expired(record.state) if Time.iso8601(record.state.fetch("expires_at")) <= @clock.call.utc
          Result.new(:ready, record.state)
        rescue ArgumentError, EncodingError, JSON::ParserError, SystemCallError
          Result.new(:corrupt, nil)
        end

        private

        def valid_baseline?(base, identity, policy)
          SessionStateRules.revision?(base) && [identity, policy].all? { |value| SessionStateRules.digest?(value) }
        end

        def valid_state?(state)
          SessionStateRules.valid?(state, @session_digest, @clock.call.utc)
        end

        def expired(state)
          @file.remove ? Result.new(:expired, state) : Result.new(:unavailable, nil)
        end

        private_constant :Result
      end

      private_constant :SessionState
    end
  end
end
