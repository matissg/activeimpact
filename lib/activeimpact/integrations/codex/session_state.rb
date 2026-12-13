# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "tempfile"
require "time"
require "tmpdir"
require_relative "../../project_files"
require_relative "session_state_rules"

module ActiveImpact
  module Integrations
    module Codex
      class SessionState
        MAX_BYTES = 16_384
        Result = Data.define(:status, :state)

        class UniqueHash < Hash
          def []=(key, value)
            raise ArgumentError, "Session state has a duplicate JSON key" if key?(key)
            super
          end
        end

        attr_reader :path

        def initialize(root:, project_id:, worktree_id:, session_id:, temp_root: Dir.tmpdir, clock: -> { Time.now.utc })
          @root, @temp_root, @clock = File.realpath(root), File.realpath(temp_root), clock
          @session_digest = Digest::SHA256.hexdigest(session_id)
          return unless valid_ids?(project_id, worktree_id)
          @directory = File.join(@temp_root, "activeimpact", "codex", "v1", project_id, worktree_id)
          @path = File.join(@directory, "#{@session_digest}.json")
          @directory = nil if inside_project?(@directory)
        rescue SystemCallError
          @directory = @path = nil
        end

        def create(base:, identity_digest:, policy_digest:)
          return :unavailable unless valid_baseline?(base, identity_digest, policy_digest) && ensure_directory
          now = @clock.call.utc
          state = {schema_version: 1, session_id_digest: @session_digest, base: base,
                   start_identity_digest: identity_digest, policy_digest: policy_digest,
                   created_at: now.iso8601(6), expires_at: SessionStateRules.expires_at(now).iso8601(6), pending_actions: []}
          atomic_create(JSON.generate(state))
        rescue JSON::GeneratorError, SystemCallError
          :unavailable
        end

        def read
          return Result.new(:unavailable, nil) unless safe_directory?
          state = JSON.parse(read_file, object_class: UniqueHash, max_nesting: 12)
          return Result.new(:corrupt, nil) unless SessionStateRules.valid?(state, @session_digest, @clock.call.utc)
          return expired(state) if Time.iso8601(state.fetch("expires_at")) <= @clock.call.utc
          Result.new(:ready, state)
        rescue Errno::ENOENT
          Result.new(:missing, nil)
        rescue ArgumentError, EncodingError, JSON::ParserError, SystemCallError
          Result.new(:corrupt, nil)
        end

        private

        def valid_ids?(project_id, worktree_id)
          [project_id, worktree_id].all? { |id| SessionStateRules.digest?(id) }
        end

        def valid_baseline?(base, identity, policy)
          SessionStateRules.revision?(base) && [identity, policy].all? { |value| SessionStateRules.digest?(value) }
        end

        def safe_directory?
          @directory && !ProjectFiles.symlink?(File::SEPARATOR, @directory) && !inside_project?(@directory) &&
            (!File.exist?(@directory) || private_directory_chain?)
        rescue SystemCallError
          false
        end

        def ensure_directory
          return false unless safe_directory?
          FileUtils.mkdir_p(@directory, mode: 0o700)
          @directory = File.realpath(@directory)
          return false if inside_project?(@directory) || ProjectFiles.symlink?(File::SEPARATOR, @directory)
          @path = File.join(@directory, File.basename(@path))
          private_directory_chain?
        rescue SystemCallError
          false
        end

        def private_directory_chain?
          directory = @directory
          until directory == @temp_root
            stat = File.lstat(directory)
            return false unless stat.directory? && !stat.symlink? && stat.uid == Process.uid && (stat.mode & 0o077).zero?
            directory = File.dirname(directory)
            return false unless directory.start_with?("#{@temp_root}/") || directory == @temp_root
          end
          true
        end

        def atomic_create(contents)
          inode = []
          Tempfile.create([".activeimpact-codex-", ".json"], @directory, mode: 0o600) do |file|
            publish(file, contents, inode)
          end
          :created
        rescue Errno::EEXIST
          :exists
        rescue Interrupt
          unlink_inode(inode.first)
          raise
        rescue SystemCallError
          :unavailable
        end

        def publish(file, contents, inode)
          file.write(contents)
          file.flush
          file.fsync
          inode << file.stat.ino
          File.link(file.path, @path)
        end

        def read_file
          raise ArgumentError unless File.const_defined?(:NOFOLLOW) && File.const_defined?(:NONBLOCK)
          before = File.lstat(@path)
          raise ArgumentError unless before.file? && !before.symlink? && before.uid == Process.uid &&
            (before.mode & 0o077).zero? && before.size <= MAX_BYTES
          File.open(@path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
            data = file.read(MAX_BYTES + 1)
            raise ArgumentError unless stable?(before, file.stat) && stable?(before, File.lstat(@path)) && data.bytesize <= MAX_BYTES
            data
          end
        end

        def stable?(left, right)
          right.file? && right.uid == Process.uid && left.dev == right.dev && left.ino == right.ino &&
            left.size == right.size && left.mtime == right.mtime && left.ctime == right.ctime
        end

        def expired(state)
          File.unlink(@path)
          Result.new(:expired, state)
        rescue SystemCallError
          Result.new(:unavailable, nil)
        end

        def unlink_inode(inode)
          File.unlink(@path) if inode && File.lstat(@path).ino == inode
        rescue SystemCallError
          nil
        end

        def inside_project?(path)
          path == @root || path.start_with?("#{@root}/")
        end

        private_constant :MAX_BYTES, :Result, :UniqueHash
      end

      private_constant :SessionState
    end
  end
end
