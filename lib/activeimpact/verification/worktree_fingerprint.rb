# frozen_string_literal: true

require "digest"
require "json"
require_relative "../version"

module ActiveImpact
  class Verification::WorktreeFingerprint
    SCHEMA_VERSION = 1
    CHUNK_SIZE = 65_536
    Observation = Data.define(:schema_version, :complete, :content_digest, :inputs_digest, :context_digest,
      :identity_digest, :project_id, :worktree_id, :base, :head, :analyzer_version, :file_count, :deleted_count, :unknown_count)
    private_constant :CHUNK_SIZE, :Observation

    attr_reader :project_id, :worktree_id

    def initialize(changes, targets:, options:, policy:, hooks: {}, extra_paths: [])
      @changes, @targets, @options, @hooks = changes, targets.sort_by(&:b), options.sort.to_h, hooks.sort.to_h
      @policy = policy&.sort&.to_h
      @policy[:limits] = @policy[:limits].sort.to_h if @policy&.dig(:limits).is_a?(Hash)
      @extra_paths = (extra_paths + @targets + ProjectFiles::OPTIONAL_INPUTS).compact.uniq
      @extra_paths << @policy[:path] if @policy.is_a?(Hash) && @policy[:present] && @policy[:path]
      scope = changes.state_scope
      @project_id = Digest::SHA256.hexdigest(scope[:project])
      @worktree_id = Digest::SHA256.hexdigest("#{scope[:worktree]}\0#{changes.root}")
    rescue ArgumentError, NoMethodError, SystemCallError
      @project_id = nil
    end

    def capture
      @head = @changes.current_head if @changes.respond_to?(:current_head)
      return incomplete_observation unless @project_id
      records = input_records(@changes.layout_inputs)
      hooks, missing_hooks = hook_digests
      unknown = unknown_count(records, missing_hooks)
      build_observation(records, hooks, unknown)
    rescue ArgumentError, EncodingError, JSON::GeneratorError, SystemCallError
      incomplete_observation
    end

    def evidence_since(start)
      observed = capture
      status = if start.complete && observed.complete
        (start.identity_digest == observed.identity_digest) ? "current" : "stale"
      else
        "unknown"
      end
      {schema_version: observed.schema_version, status: status, complete: observed.complete, head: observed.head,
       start_identity_digest: start.identity_digest,
       observed_identity_digest: observed.identity_digest, content_digest: observed.content_digest,
       inputs_digest: observed.inputs_digest, context_digest: observed.context_digest}
    end

    private

    def build_observation(records, hooks, unknown)
      inputs = digest_inputs(records)
      context = digest_context(hooks)
      complete = unknown.zero?
      Observation.new(SCHEMA_VERSION, complete, digest_contents(records), inputs, context,
        complete ? Digest::SHA256.hexdigest("#{inputs}\0#{context}") : nil, project_id, worktree_id,
        @changes.base, @head, VERSION, records.count { |row| row[1] == :file },
        records.count { |row| row[1] == :deleted }, unknown)
    end

    def input_records(sets)
      baseline, tracked, untracked = sets.values_at(:baseline, :tracked, :untracked)
      tracked_paths = (baseline + tracked).to_set
      untracked_paths = untracked.to_set
      paths = (tracked_paths | untracked_paths | @extra_paths.to_set).select do |path|
        ProjectFiles.verification_input?(path, layout: @changes.layout) || @extra_paths.include?(path)
      end
      paths.sort_by(&:b).map do |path|
        input_record(path, tracked_paths.include?(path))
      end
    end

    def input_record(path, tracked)
      file = File.join(@changes.root, path)
      return [path, (path.start_with?("spec/") ? :symlink : :unknown), nil] if ProjectFiles.symlink?(@changes.root, path)
      stat = File.lstat(file)
      return [path, :unknown, nil] unless ProjectFiles.file?(@changes.root, path)
      content, executable_bits = file_digest(file, stat)
      content ? [path, :file, content, executable_bits] : [path, :unknown, nil]
    rescue Errno::ENOENT, Errno::ENOTDIR
      return [path, :deleted, nil] if tracked
      return [path, :absent, nil] if ProjectFiles::OPTIONAL_INPUTS.include?(path)
      [path, :unknown, nil]
    rescue EncodingError, SystemCallError
      [path, :unknown, nil]
    end

    def file_digest(path, expected)
      return unless File.const_defined?(:NOFOLLOW)
      digest = Digest::SHA256.new
      stable = File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
        before = file.stat
        next false unless stable?(expected, before)
        loop do
          chunk = file.read(CHUNK_SIZE)
          break unless chunk
          digest.update(chunk)
        end
        stable?(before, file.stat) && stable?(before, File.lstat(path))
      end
      stable ? [digest.hexdigest, expected.mode & 0o111] : nil
    rescue EncodingError, SystemCallError
      nil
    end

    def stable?(left, right)
      left.dev == right.dev && left.ino == right.ino &&
        left.size == right.size && left.mtime == right.mtime && left.ctime == right.ctime
    end

    def hook_digests
      results = @hooks.filter_map do |name, program|
        [name, Digest::SHA256.hexdigest(program.to_s.b), hook_digest(program)] if program
      end
      [results, results.count { |_name, _program, digest| digest.nil? }]
    end

    def unknown_count(records, missing_hooks)
      policy_unknown = false
      if %w[worktree selected_file].include?(@policy&.dig(:source))
        policy_input = records.find { |record| record[0] == @policy[:path] }
        policy_present = policy_input&.at(1) == :file
        policy_unknown = @policy[:present] ? !policy_present || policy_input[2] != @policy[:source_digest] : policy_present
      end
      records.count { |record| record[1] == :unknown } + missing_hooks + (@policy ? 0 : 1) + (policy_unknown ? 1 : 0)
    end

    def hook_digest(program)
      path = resolve_hook(program)
      return unless path && !ProjectFiles.symlink?(File::SEPARATOR, path)
      stat = File.lstat(path)
      file_digest(path, stat) if stat.file?
    rescue EncodingError, SystemCallError
      nil
    end

    def resolve_hook(program)
      return File.expand_path(program) if File.absolute_path(program) == program
      return File.expand_path(program, @changes.root) if program.include?(File::SEPARATOR)
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map do |directory|
        File.join(File.expand_path(directory, @changes.root), program)
      end.find { |path| File.exist?(path) || File.symlink?(path) }
    end

    def digest_contents(records)
      digest = Digest::SHA256.new
      records.filter_map { |row| row[2] if row[1] == :file }.sort.each { |value| digest.update(value) }
      digest.hexdigest
    end

    def digest_inputs(records)
      digest = Digest::SHA256.new
      records.each do |path, state, content, executable_bits|
        digest.update(state.to_s).update([path.bytesize].pack("Q>")).update(path.b).update(content.to_s)
        digest.update([executable_bits.to_i].pack("N"))
      end
      digest.hexdigest
    end

    def digest_context(hooks)
      context = {schema_version: SCHEMA_VERSION, base: @changes.base, head: @head, analyzer_version: VERSION,
                 targets: @targets, options: @options, policy: @policy, hooks: hooks, layout: [@changes.layout.roots, @changes.layout.omissions]}
      Digest::SHA256.hexdigest(JSON.generate(context))
    end

    def incomplete_observation
      digest = Digest::SHA256.hexdigest("")
      Observation.new(SCHEMA_VERSION, false, digest, digest, digest, nil, project_id, worktree_id,
        @changes.base, @head, VERSION, 0, 0, 1)
    end
  end
end
