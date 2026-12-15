# frozen_string_literal: true

require "json"
require "digest"
require "tempfile"
require_relative "rspec_execution_evidence"

module ActiveImpact
  class Verification
    class Receipt
      SCHEMA_VERSION = 2
      private_constant :SCHEMA_VERSION
      attr_reader :path

      def initialize(path, root:)
        raise ArgumentError, "Receipt path must name a new file outside the project" if path.to_s.empty?
        @root = File.realpath(root)
        expanded = File.expand_path(path.to_s, @root)
        @directory = File.realpath(File.dirname(expanded))
        @path = File.join(@directory, File.basename(expanded))
        validate_destination
      rescue SystemCallError
        raise ArgumentError, "Receipt parent must be an existing directory outside the project"
      end

      def write(payload)
        Tempfile.create([".activeimpact-receipt-", ".json"], @directory, mode: 0o600) do |file|
          file.write(JSON.generate(payload))
          file.flush
          file.fsync
          File.link(file.path, path)
        rescue Interrupt
          remove_partial_publication(file)
          raise
        end
        true
      rescue Errno::EEXIST
        raise ArgumentError, "Receipt destination must be new"
      end

      def payload(start:, finish:, freshness:, plan:, size:, recommendation:, steps:, result:, execution:)
        execution ||= RSpecExecutionEvidence.unavailable(:not_run)
        {schema_version: SCHEMA_VERSION, command: "verify", result: result,
         identity: identity_evidence(start, finish, freshness), targets: target_evidence(plan),
         scope: {recommendation: recommendation}, size: size_evidence(size),
         hooks: {quality: steps[:quality], preparation: steps[:preparation]},
         rspec: steps[:rspec].merge(execution: execution.to_h)}
      end

      def self.target_digest(targets)
        Digest::SHA256.hexdigest(JSON.generate(targets.sort_by(&:b)))
      end

      private

      def identity_evidence(start, finish, freshness)
        {status: freshness, complete: start.complete && finish.complete,
         start_complete: start.complete, finish_complete: finish.complete,
         project_id: finish.project_id, worktree_id: finish.worktree_id,
         base: finish.base, head: finish.head, analyzer_version: finish.analyzer_version,
         start_identity_digest: start.identity_digest, observed_identity_digest: finish.identity_digest,
         content_digest: finish.content_digest, inputs_digest: finish.inputs_digest, context_digest: finish.context_digest,
         file_count: finish.file_count, deleted_count: finish.deleted_count, unknown_count: finish.unknown_count}
      end

      def target_evidence(plan)
        {sha256: self.class.target_digest(plan.targets), count: plan.targets.size}
      end

      def size_evidence(size)
        {status: size.fetch(:status), limits: size[:limits], source: size[:source],
         uncertain_references: size[:uncertain_references]}
      end

      def validate_destination
        raise ArgumentError, "Receipt path must be outside the analyzed project" if inside_project?(path)
        raise ArgumentError, "Receipt destination must be new" if File.exist?(path) || File.symlink?(path)
      end

      def inside_project?(candidate)
        candidate == @root || candidate.start_with?("#{@root}/")
      end

      def remove_partial_publication(temporary)
        return unless temporary && File.exist?(path) && File.identical?(temporary.path, path)
        File.unlink(path)
      rescue SystemCallError
        nil
      end
    end
  end
end
