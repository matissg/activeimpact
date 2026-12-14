# frozen_string_literal: true

require "digest"
require "json"
require "time"
require "tmpdir"
require_relative "session_state_rules"
require_relative "../private_state_file"
require_relative "state_path"

module ActiveImpact
  module Integration
    module Codex
      class SessionState
        Result = Data.define(:status, :state)

        attr_reader :path

        def initialize(root:, project_id:, worktree_id:, session_id:, temp_root: Dir.tmpdir, clock: -> { Time.now.utc })
          @clock = clock
          @session_digest = Digest::SHA256.hexdigest(session_id)
          @file = PrivateStateFile.new(root: root,
            relative_path: StatePath.for(project_id: project_id, worktree_id: worktree_id,
              scope_id: session_id, namespace: :session), temp_root: temp_root)
          @path = @file.path
        end

        def create(base:, identity_digest:, policy_digest:)
          return :unavailable unless valid_baseline?(base, identity_digest, policy_digest)
          now = @clock.call.utc
          state = {schema_version: 2, session_id_digest: @session_digest, base: base,
                   start_identity_digest: identity_digest, policy_digest: policy_digest,
                   created_at: now.iso8601(6), expires_at: SessionStateRules.expires_at(now).iso8601(6),
                   active_turn_digest: nil, pending_turn_digest: nil, pending_actions: []}
          @file.create(state)
        rescue JSON::GeneratorError, SystemCallError
          :unavailable
        end

        def activate_turn(turn_id:)
          digest = Digest::SHA256.hexdigest(turn_id)
          update_state do |state|
            next state if state["schema_version"] == 2 && state["active_turn_digest"] == digest
            state.merge("schema_version" => 2, "active_turn_digest" => digest,
              "pending_turn_digest" => nil, "pending_actions" => [])
          end
        end

        def record_pending_actions(turn_id:, actions:)
          return :corrupt unless SessionStateRules.valid_actions?(actions) && !actions.empty?
          digest = Digest::SHA256.hexdigest(turn_id)
          update_state do |state|
            next :superseded unless state["schema_version"] == 2 && state["active_turn_digest"] == digest
            state.merge("pending_turn_digest" => digest, "pending_actions" => actions)
          end
        end

        def finish_turn(turn_id:)
          digest = Digest::SHA256.hexdigest(turn_id)
          update_state do |state|
            next :superseded unless state["active_turn_digest"] == digest
            state.merge("active_turn_digest" => nil, "pending_turn_digest" => nil, "pending_actions" => [])
          end
        end

        def read
          state = nil
          status = @file.update do |record|
            state = record
            (valid_state?(record) && Time.iso8601(record.fetch("expires_at")) <= @clock.call.utc) ? :remove : :unchanged
          end
          return Result.new(:expired, state) if status == :removed
          return Result.new(status, nil) unless status == :unchanged
          return Result.new(:corrupt, nil) unless valid_state?(state)
          Result.new(:ready, state)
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

        def update_state
          @file.update do |state|
            next :corrupt unless valid_state?(state)
            next :expired if Time.iso8601(state.fetch("expires_at")) <= @clock.call.utc
            yield state
          end
        rescue ArgumentError, EncodingError, JSON::GeneratorError, SystemCallError
          :unavailable
        end

        private_constant :Result
      end

      private_constant :SessionState
    end
  end
end
