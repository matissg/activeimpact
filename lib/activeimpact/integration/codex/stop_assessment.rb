# frozen_string_literal: true

require "digest"
require "json"
require_relative "../../changes"
require_relative "../../policy"
require_relative "../../review"
require_relative "../../verification/evidence"
require_relative "../../verification/scope"
require_relative "../../verification/spec_plan"
require_relative "../../verification/worktree_fingerprint"
require_relative "../../presentation/corrective_feedback"
require_relative "task_state"

module ActiveImpact
  module Integration
    module Codex
      class StopAssessment
        Outcome = Data.define(:status, :finding_fingerprint, :feedback)

        def initialize(root:, scope:, receipt_path:)
          @root, @scope, @receipt_path = root, scope, receipt_path
        end

        def call
          changes = Changes.new(root: @root, base: @scope.fetch("base"))
          return outcome(:unresolved) unless changes.base == @scope.fetch("base")
          return outcome(:unchanged) if changes.paths.empty?
          policy = Policy.new(changes, trusted: true)
          return outcome(:unresolved) unless TaskState.policy_digest(policy) == @scope.fetch("policy_digest")
          review = review_report(changes, policy)
          return outcome(:unresolved) unless current_review?(review)
          assess_review(changes, policy, review)
        rescue ArgumentError, EncodingError, JSON::GeneratorError, SystemCallError
          outcome(:unresolved)
        end

        private

        def review_report(changes, policy)
          fingerprint = Verification::WorktreeFingerprint.new(changes, targets: [], options: {command: "review"},
            policy: TaskState.policy_details(policy))
          starting = fingerprint.capture
          ::ActiveImpact::Review.new(changes, policy: policy, limits: policy.effective_limits({}, trusted: true),
            policy_source: "trusted_base", fingerprint: fingerprint, starting_observation: starting).to_h
        end

        def current_review?(review)
          review.fetch(:complete) && review.dig(:worktree, :status) == "current"
        end

        def assess_review(changes, policy, review)
          evidence = evidence_report(changes, policy, review)
          feedback = Presentation::CorrectiveFeedback.new(review, verification: evidence).to_h
          fingerprint = Digest::SHA256.hexdigest(JSON.generate(feedback))
          return outcome(:blocker, fingerprint, feedback) if blocker?(review, evidence)
          return outcome(:clear, fingerprint, feedback) if clear?(review, evidence)
          outcome(:unresolved, fingerprint, feedback)
        end

        def evidence_report(changes, policy, review)
          plan = Verification::SpecPlan.new(root: @root, paths: changes.paths)
          scope = Verification::Scope.new(root: @root, paths: changes.paths,
            previous_paths: changes.previous_paths, previous_options: changes.previous_rspec_options)
          size = TaskState.policy_details(policy).merge(status: size_status(review))
          Verification::Evidence.new(changes: changes, plan: plan, scope: scope, size: size,
            fingerprint_policy: size, receipt_path: existing_receipt_path, impact: false).to_h
        end

        def existing_receipt_path
          @receipt_path if File.exist?(@receipt_path) || File.symlink?(@receipt_path)
        end

        def size_status(review)
          size_failure?(review) ? "failed" : "passed"
        end

        def size_failure?(review)
          review.fetch(:findings).any? { |finding| finding[:code] == "size_growth" }
        end

        def blocker?(review, evidence)
          size_failure?(review) || evidence[:status] == "rejected" &&
            evidence.fetch(:reason_codes).include?("receipt_not_passing")
        end

        def clear?(review, evidence)
          !size_failure?(review) && evidence[:status] == "satisfied" && current_review?(review)
        end

        def outcome(status, fingerprint = nil, feedback = nil)
          Outcome.new(status, fingerprint, feedback)
        end

        private_constant :Outcome
      end

      private_constant :StopAssessment
    end
  end
end
