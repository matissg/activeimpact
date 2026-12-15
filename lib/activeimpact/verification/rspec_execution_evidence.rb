# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "tmpdir"

module ActiveImpact
  class Verification
    class RSpecExecutionEvidence
      MAX_BYTES = 1_048_576
      MAX_TARGETS = 4_096
      MAX_ARGUMENT_BYTES = 65_536
      MAX_MANIFEST_BYTES = (MAX_TARGETS * 67) + 2
      PROOF_FIELDS = %w[complete dry_run files_to_run schema_version status targets].freeze
      TARGET_FIELDS = %w[defined failed passed pending sha256 started].freeze

      Target = Data.define(:sha256, :defined_count, :started, :passed, :failed, :pending) do
        def to_h = {sha256: sha256, defined: defined_count, started: started, passed: passed, failed: failed, pending: pending}
      end
      private_constant :MAX_BYTES, :MAX_TARGETS, :MAX_ARGUMENT_BYTES, :MAX_MANIFEST_BYTES,
        :PROOF_FIELDS, :TARGET_FIELDS, :Target

      Proof = Data.define(:status, :reason, :dry_run, :files_to_run, :targets) do
        def to_h
          {schema_version: 1, status: status.to_s, complete: status == :complete, dry_run: dry_run,
           reason: reason&.to_s, files_to_run: files_to_run, targets: targets.map(&:to_h)}
        end
      end
      private_constant :Proof

      class UniqueHash < Hash
        def []=(key, value)
          raise ArgumentError, "Execution evidence has a duplicate JSON key" if key?(key)
          super
        end
      end
      private_constant :UniqueHash

      def self.unavailable(reason) = Proof.new(:unavailable, reason, nil, [], [])
      def self.max_bytes = MAX_BYTES
      def self.max_targets = MAX_TARGETS
      def self.max_argument_bytes = MAX_ARGUMENT_BYTES
      def self.max_manifest_bytes = MAX_MANIFEST_BYTES

      def self.limit_reason(targets)
        return :target_limit if targets.size > MAX_TARGETS
        :argument_limit if targets.sum(&:bytesize) > MAX_ARGUMENT_BYTES
      end

      def self.from_validated_payload(payload)
        targets = payload["targets"].map do |target|
          Target.new(*target.values_at("sha256", "defined", "started", "passed", "failed", "pending"))
        end
        Proof.new(:complete, nil, payload["dry_run"], payload["files_to_run"], targets)
      end

      def self.valid_target_list?(targets, files_to_run)
        targets.is_a?(Array) && targets.size <= max_targets && valid_digest_list?(files_to_run) &&
          targets.all? { |target| valid_target?(target) } && targets.map { |target| target["sha256"] } == files_to_run
      end

      def self.valid_digest_list?(values)
        values.is_a?(Array) && values.all? { |value| digest?(value) } && values == values.uniq.sort_by(&:b)
      end

      def self.valid_target?(target)
        target.is_a?(Hash) && target.keys.all?(String) && target.keys.sort == TARGET_FIELDS.sort && digest?(target["sha256"]) &&
          %w[defined started passed failed pending].all? { |key| nonnegative?(target[key]) } && target["started"] <= target["defined"] &&
          target["passed"] + target["failed"] + target["pending"] <= target["started"]
      end

      def self.digest?(value)
        value.is_a?(String) && value.match?(/\A[0-9a-f]{64}\z/)
      end
      private_class_method :digest?

      def self.nonnegative?(value)
        value.instance_of?(Integer) && value >= 0
      end
      private_class_method :nonnegative?

      def initialize(root:, targets:)
        @root = File.realpath(root)
        @reason = self.class.limit_reason(targets)
        digests = @reason ? [] : targets.map { |path| digest_path(path) }
        @reason ||= :target_mismatch if digests.any?(&:nil?)
        @target_digests = digests.compact.sort_by(&:b)
        create_directory unless @reason
      rescue ArgumentError, SystemCallError
        @reason = :temporary_storage_unavailable
        cleanup
      end

      def arguments
        @path ? ["--require", File.expand_path("rspec_execution_reporter.rb", __dir__)] : []
      end

      def environment
        return {} unless @path
        {"ACTIVEIMPACT_RSPEC_EVIDENCE_PATH" => @path,
         "ACTIVEIMPACT_RSPEC_TARGET_MANIFEST_PATH" => @manifest_path}
      end

      def read
        return self.class.unavailable(@reason || :missing) unless @path
        payload = read_payload
        return self.class.unavailable(:malformed) unless valid_shape?(payload)
        return self.class.unavailable(:mismatch) unless payload["files_to_run"] == @target_digests
        self.class.from_validated_payload(payload)
      rescue Errno::ENOENT
        self.class.unavailable(:missing)
      rescue ArgumentError, EncodingError, JSON::ParserError, SystemCallError
        self.class.unavailable(:malformed)
      ensure
        cleanup
      end

      private

      def create_directory
        @directory = Dir.mktmpdir("activeimpact-rspec-")
        if @directory == @root || @directory.start_with?("#{@root}/")
          cleanup
          @reason = :temporary_storage_unavailable
        else
          @path = File.join(@directory, "evidence.json")
          @manifest_path = File.join(@directory, "targets.json")
          write_target_manifest
        end
      end

      def write_target_manifest
        File.open(@manifest_path, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
          file.write(JSON.generate(@target_digests))
          file.flush
          file.fsync
        end
      end

      def read_payload
        raise ArgumentError, "Safe execution evidence reads are unavailable" unless File.const_defined?(:NOFOLLOW) && File.const_defined?(:NONBLOCK)
        before = File.lstat(@path)
        raise ArgumentError, "Execution evidence must be a private regular file" unless before.file? && !before.symlink? && (before.mode & 0o077).zero?
        File.open(@path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
          opened = file.stat
          data = file.read(MAX_BYTES + 1)
          stats = [before, opened, file.stat, File.lstat(@path)]
          stable = stats.each_cons(2).all? do |left, right|
            left.file? && right.file? && left.dev == right.dev && left.ino == right.ino &&
              left.size == right.size && left.mtime == right.mtime && left.ctime == right.ctime
          end
          raise ArgumentError, "Execution evidence is too large or changed" unless stable && data.bytesize <= MAX_BYTES
          JSON.parse(data, object_class: UniqueHash, max_nesting: 8)
        end
      end

      def valid_shape?(payload)
        exact_fields?(payload, PROOF_FIELDS) && payload["schema_version"] == 1 &&
          payload["status"] == "complete" && payload["complete"].equal?(true) &&
          [true, false].include?(payload["dry_run"]) &&
          self.class.valid_target_list?(payload["targets"], payload["files_to_run"])
      end

      def exact_fields?(value, fields)
        value.is_a?(Hash) && value.keys.sort == fields.sort
      end

      def digest_path(path)
        relative = File.expand_path(path, @root).delete_prefix("#{@root}/")
        return if relative == File.expand_path(path, @root) || relative.start_with?("../")
        Digest::SHA256.hexdigest(relative.b)
      end

      def cleanup
        FileUtils.remove_entry(@directory) if @directory && File.exist?(@directory)
        @directory = @path = @manifest_path = nil
      rescue SystemCallError
        nil
      end
    end
  end
end
