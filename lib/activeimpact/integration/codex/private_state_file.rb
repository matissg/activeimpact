# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "tempfile"
require "tmpdir"
require_relative "../../project_files"

module ActiveImpact
  module Integration
    module Codex
      class PrivateStateFile
        MAX_BYTES = 16_384
        ReadResult = Data.define(:status, :state)

        class UniqueHash < Hash
          def []=(key, value)
            raise ArgumentError, "Local state has a duplicate JSON key" if key?(key)
            super
          end
        end

        attr_reader :path

        def initialize(root:, project_id:, worktree_id:, scope_id:, temp_root: Dir.tmpdir, namespace: :session)
          @root, @temp_root = File.realpath(root), File.realpath(temp_root)
          return unless valid_scope?(project_id, worktree_id, namespace)
          path = File.join(@temp_root, "activeimpact", "codex", "v1", project_id, worktree_id)
          @directory = (namespace == :task) ? File.join(path, "tasks") : path
          @path = File.join(@directory, "#{Digest::SHA256.hexdigest(scope_id)}.json")
          @directory = nil if inside_project?(@directory)
        rescue SystemCallError
          @directory = @path = nil
        end

        def read
          return ReadResult.new(:unavailable, nil) unless safe_directory?
          return ReadResult.new(:missing, nil) unless File.directory?(@directory)
          result = with_state_lock { read_record }
          result.is_a?(ReadResult) ? result : ReadResult.new(:unavailable, nil)
        end

        def create(state)
          return :unavailable unless ensure_directory
          with_state_lock { atomic_create(JSON.generate(state)) }
        rescue JSON::GeneratorError, SystemCallError
          :unavailable
        end

        def update
          return :unavailable unless safe_directory?
          return :missing unless File.directory?(@directory)
          with_state_lock do
            record = read_record
            next record.status unless record.status == :ready
            replacement = yield(record.state)
            next ((File.unlink(@path) == 1) ? :removed : :unavailable) if replacement == :remove
            next replacement unless replacement.is_a?(Hash)
            atomic_replace(JSON.generate(replacement))
          end
        rescue JSON::GeneratorError, SystemCallError
          :unavailable
        end

        def remove
          with_state_lock { File.unlink(@path) } == 1
        rescue SystemCallError
          false
        end

        private

        def read_record
          state = JSON.parse(read_file, object_class: UniqueHash, max_nesting: 12)
          ReadResult.new(:ready, state)
        rescue Errno::ENOENT
          ReadResult.new(:missing, nil)
        rescue ArgumentError, EncodingError, JSON::ParserError, SystemCallError
          ReadResult.new(:corrupt, nil)
        end

        def valid_scope?(project_id, worktree_id, namespace)
          [project_id, worktree_id].all? { |id| id.is_a?(String) && id.match?(/\A[0-9a-f]{64}\z/) } &&
            %i[session task].include?(namespace)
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
            file.write(contents)
            file.flush
            file.fsync
            inode << file.stat.ino
            File.link(file.path, @path)
          end
          :created
        rescue SystemCallError => error
          error.is_a?(Errno::EEXIST) ? :exists : :unavailable
        rescue Interrupt
          unlink_inode(inode.first)
          raise
        end

        def atomic_replace(contents)
          Tempfile.create([".activeimpact-codex-", ".json"], @directory, mode: 0o600) do |file|
            file.write(contents)
            file.flush
            file.fsync
            File.rename(file.path, @path)
          end
          :updated
        rescue SystemCallError
          :unavailable
        end

        def with_state_lock
          return :unavailable unless safe_directory? && File.const_defined?(:NOFOLLOW)
          File.open(File.join(@directory, ".state.lock"), File::RDWR | File::CREAT | File::NOFOLLOW, 0o600) do |lock|
            lock.flock(File::LOCK_EX) ? yield : :unavailable
          end
        rescue SystemCallError
          :unavailable
        end

        def read_file
          raise ArgumentError unless File.const_defined?(:NOFOLLOW) && File.const_defined?(:NONBLOCK)
          before = File.lstat(@path)
          raise ArgumentError unless before.file? && before.nlink == 1 && !before.symlink? && before.uid == Process.uid &&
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

        def unlink_inode(inode)
          File.unlink(@path) if inode && File.lstat(@path).ino == inode
        rescue SystemCallError
          nil
        end

        def inside_project?(path)
          path == @root || path.start_with?("#{@root}/")
        end
      end

      private_constant :PrivateStateFile
    end
  end
end
