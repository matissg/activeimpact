# frozen_string_literal: true

require "json"
require_relative "receipt"
require_relative "rspec_execution_evidence"

module ActiveImpact
  class Verification::ReceiptReader
    MAX_BYTES = 65_536
    SUPPORTED_SCHEMA_VERSIONS = [1, 2].freeze
    ROOT_FIELDS = %w[command hooks identity result rspec schema_version scope size targets].freeze
    IDENTITY_FIELDS = %w[analyzer_version base complete content_digest context_digest deleted_count finish_complete
      head inputs_digest observed_identity_digest project_id start_complete start_identity_digest status unknown_count
      file_count worktree_id].freeze
    EXECUTION_FIELDS = %w[complete dry_run files_to_run reason schema_version status targets].freeze
    EXECUTION_TARGET_FIELDS = %w[defined failed passed pending sha256 started].freeze

    class UniqueHash < Hash
      def []=(key, value)
        raise ArgumentError, "Receipt has a duplicate JSON key" if key?(key)
        super
      end
    end
    private_constant :MAX_BYTES, :SUPPORTED_SCHEMA_VERSIONS, :ROOT_FIELDS, :IDENTITY_FIELDS,
      :EXECUTION_FIELDS, :EXECUTION_TARGET_FIELDS, :UniqueHash

    def self.read(path)
      new(path).read
    end

    def initialize(path)
      raise ArgumentError, "Receipt path is required" if path.to_s.empty?
      @path = File.expand_path(path.to_s)
    end

    def read
      payload = JSON.parse(read_file, object_class: UniqueHash, max_nesting: 12)
      raise ArgumentError, "Receipt schema is malformed" unless valid_payload?(payload)
      payload
    rescue JSON::ParserError, EncodingError, SystemCallError
      raise ArgumentError, "Receipt is malformed or unreadable"
    end

    private

    def read_file
      raise ArgumentError, "Safe receipt reads are unavailable" unless File.const_defined?(:NOFOLLOW) && File.const_defined?(:NONBLOCK)
      before = File.lstat(@path)
      raise ArgumentError, "Receipt must be a regular file" unless before.file? && !before.symlink?
      File.open(@path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
        opened = file.stat
        data = file.read(MAX_BYTES + 1)
        raise ArgumentError, "Receipt is too large or changed while being read" unless stable?(before, opened) && stable?(opened, file.stat) && stable?(opened, File.lstat(@path)) && data.bytesize <= MAX_BYTES
        data
      end
    end

    def stable?(left, right)
      left.file? && right.file? && left.dev == right.dev && left.ino == right.ino &&
        left.size == right.size && left.mtime == right.mtime && left.ctime == right.ctime
    end

    def valid_payload?(payload)
      exact_fields?(payload, ROOT_FIELDS) && payload["schema_version"].instance_of?(Integer) &&
        SUPPORTED_SCHEMA_VERSIONS.include?(payload["schema_version"]) && payload["command"] == "verify" &&
        %w[passed failed interrupted stale unknown skipped].include?(payload["result"]) &&
        valid_identity?(payload["identity"]) && valid_targets?(payload["targets"]) &&
        valid_scope?(payload["scope"]) && valid_size?(payload["size"]) && valid_steps?(payload)
    end

    def valid_identity?(identity)
      exact_fields?(identity, IDENTITY_FIELDS) && digest?(identity["project_id"]) && digest?(identity["worktree_id"]) &&
        revision?(identity["base"]) && revision?(identity["head"]) && string?(identity["analyzer_version"]) &&
        %w[current stale unknown].include?(identity["status"]) && boolean?(identity["complete"]) &&
        boolean?(identity["start_complete"]) && boolean?(identity["finish_complete"]) &&
        %w[start_identity_digest observed_identity_digest content_digest inputs_digest context_digest].all? { |key| nullable_digest?(identity[key]) } &&
        %w[file_count deleted_count unknown_count].all? { |key| nonnegative?(identity[key]) }
    end

    def valid_targets?(targets)
      exact_fields?(targets, %w[count sha256]) && nonnegative?(targets["count"]) && digest?(targets["sha256"])
    end

    def valid_scope?(scope)
      exact_fields?(scope, ["recommendation"]) &&
        exact_fields?(scope["recommendation"], %w[action reason_codes]) &&
        %w[full_suite selected_targets manual_review].include?(scope.dig("recommendation", "action")) &&
        scope.dig("recommendation", "reason_codes").is_a?(Array) &&
        (scope.dig("recommendation", "reason_codes") - %w[shared_setup near_full no_targets]).empty?
    end

    def valid_size?(size)
      exact_fields?(size, %w[limits source status uncertain_references]) && %w[passed failed].include?(size["status"]) &&
        %w[worktree trusted_base].include?(size["source"]) &&
        exact_fields?(size["limits"], %w[method_limit type_limit]) && size["limits"].values.all? { |value| value.instance_of?(Integer) && value.positive? } &&
        string?(size["uncertain_references"])
    end

    def valid_steps?(payload)
      exact_fields?(payload["hooks"], %w[preparation quality]) &&
        %w[preparation quality].all? { |step| valid_step?(payload.dig("hooks", step)) } &&
        valid_rspec_step?(payload)
    end

    def valid_rspec_step?(payload)
      rspec = payload.fetch("rspec")
      return false unless rspec.is_a?(Hash)
      step = rspec.slice("status", "exit_status", "signal")
      if payload["schema_version"] == 1
        return exact_fields?(rspec, %w[example_count exit_status signal status]) &&
            rspec["example_count"].nil? && valid_step?(step)
      end
      exact_fields?(rspec, %w[execution exit_status signal status]) &&
        valid_step?(step) && valid_execution?(rspec["execution"])
    end

    def valid_execution?(execution)
      return false unless exact_fields?(execution, EXECUTION_FIELDS) && execution["schema_version"] == 1
      return unavailable_execution?(execution) if execution["status"] == "unavailable"
      execution["status"] == "complete" && execution["complete"].equal?(true) &&
        boolean?(execution["dry_run"]) && execution["reason"].nil? && valid_execution_targets?(execution)
    end

    def unavailable_execution?(execution)
      execution["complete"].equal?(false) && execution["dry_run"].nil? &&
        %w[malformed missing mismatch not_run target_limit target_mismatch temporary_storage_unavailable].include?(execution["reason"]) &&
        execution["files_to_run"] == [] && execution["targets"] == []
    end

    def valid_execution_targets?(execution)
      files = execution["files_to_run"]
      targets = execution["targets"]
      digest_list?(files) && targets.is_a?(Array) &&
        targets.size <= Verification::RSpecExecutionEvidence.max_targets &&
        targets.all? { |target| valid_execution_target?(target) } &&
        targets.map { |target| target["sha256"] } == files
    end

    def valid_execution_target?(target)
      exact_fields?(target, EXECUTION_TARGET_FIELDS) && digest?(target["sha256"]) &&
        %w[defined started passed failed pending].all? { |key| nonnegative?(target[key]) } &&
        target["started"] <= target["defined"] &&
        target["passed"] + target["failed"] + target["pending"] <= target["started"]
    end

    def digest_list?(values)
      values.is_a?(Array) && values.all? { |value| digest?(value) } && values == values.uniq.sort_by(&:b)
    end

    def valid_step?(step)
      return false unless exact_fields?(step, %w[exit_status signal status])
      status, exit_status, signal = step.values_at("status", "exit_status", "signal")
      return exit_status.instance_of?(Integer) && exit_status.zero? && signal.nil? if status == "passed"
      return exit_status.instance_of?(Integer) && !exit_status.zero? && signal.nil? if status == "failed"
      return exit_status.nil? && signal.instance_of?(Integer) if status == "interrupted"
      status == "skipped" && exit_status.nil? && signal.nil?
    end

    def exact_fields?(value, fields)
      value.is_a?(Hash) && value.keys.sort == fields.sort
    end

    def digest?(value)
      value.is_a?(String) && value.match?(/\A[0-9a-f]{64}\z/)
    end

    def nullable_digest?(value)
      value.nil? || digest?(value)
    end

    def revision?(value)
      value.is_a?(String) && value.match?(/\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/)
    end

    def string?(value)
      value.is_a?(String)
    end

    def nonnegative?(value)
      value.instance_of?(Integer) && value >= 0
    end

    def boolean?(value)
      value.equal?(true) || value.equal?(false)
    end
  end
end
