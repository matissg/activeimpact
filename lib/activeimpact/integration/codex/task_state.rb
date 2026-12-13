# frozen_string_literal: true

require "digest"
require "json"
require "time"
require "tmpdir"
require_relative "session_state_rules"
require_relative "task_state_rules"
require_relative "private_state_file"

module ActiveImpact
  module Integration
    module Codex
      class TaskState
        Result = Data.define(:status, :state)

        def self.policy_details(policy)
          {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
           source: "trusted_base", limits: policy.effective_limits({}, trusted: true),
           uncertain_references: policy.uncertain_references}
        end

        def self.policy_digest(policy)
          Digest::SHA256.hexdigest(JSON.generate(policy_details(policy)))
        end

        def initialize(root:, project_id:, worktree_id:, session_id:, turn_id:, temp_root: Dir.tmpdir,
          clock: -> { Time.now.utc })
          @clock = clock
          @session_digest = Digest::SHA256.hexdigest(session_id)
          @task_digest = Digest::SHA256.hexdigest(turn_id)
          scope_id = "#{@session_digest}\0#{@task_digest}"
          @state_file = state_file(root, project_id, worktree_id, scope_id, temp_root)
          @attempt_file = state_file(root, project_id, worktree_id, "#{scope_id}\0attempt", temp_root)
          @handoff_file = state_file(root, project_id, worktree_id, "#{scope_id}\0handoff", temp_root)
          @cancellation_file = state_file(root, project_id, worktree_id, "#{scope_id}\0cancellation", temp_root)
        end

        def create(base:, identity_digest:, policy_digest:)
          now = @clock.call.utc
          state = {"schema_version" => 1, "session_id_digest" => @session_digest,
                   "task_id_digest" => @task_digest, "base" => base,
                   "start_identity_digest" => identity_digest, "policy_digest" => policy_digest,
                   "created_at" => now.iso8601(6), "expires_at" => SessionStateRules.expires_at(now).iso8601(6)}
          return :unavailable unless TaskStateRules.valid_scope?(state, @session_digest, @task_digest, now)
          @state_file.create(state)
        rescue JSON::GeneratorError, SystemCallError
          :unavailable
        end

        def read
          result = read_record(@state_file, :scope)
          return result unless result.status == :ready
          return expired(@state_file, result.state) if expired?(result.state)
          result
        end

        def claim_attempt(fingerprint)
          cancelled = cancellation
          return :cancelled if cancelled.status == :ready
          return :unavailable unless cancelled.status == :missing
          now = @clock.call.utc
          attempt = {"schema_version" => 1, "session_id_digest" => @session_digest,
                     "task_id_digest" => @task_digest, "attempt_count" => 1,
                     "finding_fingerprint" => fingerprint, "created_at" => now.iso8601(6),
                     "expires_at" => SessionStateRules.expires_at(now).iso8601(6)}
          return :unavailable unless TaskStateRules.valid_attempt?(attempt, @session_digest, @task_digest, now)
          @attempt_file.create(attempt)
        rescue JSON::GeneratorError, SystemCallError
          :unavailable
        end

        def attempt
          result = read_record(@attempt_file, :attempt)
          return result unless result.status == :ready
          expired?(result.state) ? expired(@attempt_file, result.state) : result
        end

        def claim_handoff(fingerprint:, reason:)
          now = @clock.call.utc
          handoff = {"schema_version" => 1, "session_id_digest" => @session_digest,
                     "task_id_digest" => @task_digest, "finding_fingerprint" => fingerprint,
                     "reason" => reason, "created_at" => now.iso8601(6),
                     "expires_at" => SessionStateRules.expires_at(now).iso8601(6)}
          return :unavailable unless TaskStateRules.valid_handoff?(handoff, @session_digest, @task_digest, now)
          @handoff_file.create(handoff)
        rescue JSON::GeneratorError, SystemCallError
          :unavailable
        end

        def handoff
          result = read_record(@handoff_file, :handoff)
          return result unless result.status == :ready
          expired?(result.state) ? expired(@handoff_file, result.state) : result
        end

        def claim_cancellation
          now = @clock.call.utc
          state = {"schema_version" => 1, "session_id_digest" => @session_digest,
                   "task_id_digest" => @task_digest, "created_at" => now.iso8601(6),
                   "expires_at" => SessionStateRules.expires_at(now).iso8601(6)}
          return :unavailable unless TaskStateRules.valid_cancellation?(state, @session_digest, @task_digest, now)
          @cancellation_file.create(state)
        rescue JSON::GeneratorError, SystemCallError
          :unavailable
        end

        def cancellation
          result = read_record(@cancellation_file, :cancellation)
          return result unless result.status == :ready
          expired?(result.state) ? expired(@cancellation_file, result.state) : result
        end

        def receipt_path
          @state_file.path&.sub(/\.json\z/, ".receipt-0.json")
        end

        def retry_receipt_path
          @state_file.path&.sub(/\.json\z/, ".receipt-1.json")
        end

        private

        def state_file(root, project_id, worktree_id, scope_id, temp_root)
          PrivateStateFile.new(root: root, project_id: project_id, worktree_id: worktree_id,
            scope_id: scope_id, temp_root: temp_root, namespace: :task)
        end

        def read_record(file, kind)
          record = file.read
          return Result.new(record.status, nil) unless record.status == :ready
          valid = valid_record?(kind, record.state)
          valid ? Result.new(:ready, record.state) : Result.new(:corrupt, nil)
        rescue ArgumentError, EncodingError, JSON::ParserError, SystemCallError
          Result.new(:corrupt, nil)
        end

        def valid_record?(kind, state)
          now = @clock.call.utc
          case kind
          when :scope then TaskStateRules.valid_scope?(state, @session_digest, @task_digest, now)
          when :attempt then TaskStateRules.valid_attempt?(state, @session_digest, @task_digest, now)
          when :handoff then TaskStateRules.valid_handoff?(state, @session_digest, @task_digest, now)
          when :cancellation then TaskStateRules.valid_cancellation?(state, @session_digest, @task_digest, now)
          end
        end

        def expired?(state)
          Time.iso8601(state.fetch("expires_at")) <= @clock.call.utc
        end

        def expired(file, state)
          file.remove ? Result.new(:expired, state) : Result.new(:unavailable, nil)
        end

        private_constant :Result
      end

      private_constant :TaskState
    end
  end
end
