# frozen_string_literal: true

require "open3"
require "stringio"
require "digest"
require_relative "project_layout"

module ActiveImpact
  class Changes
    attr_reader :root, :base, :files, :paths, :previous_paths

    def initialize(root: ".", base: nil)
      @root = File.realpath(root)
      @base = git("merge-base", "HEAD", resolve(base || default_ref)).strip
      @files = {}
      @originals = {}
      @previous_paths = Set.new
      @paths = []
      collect
    end

    def previous(path)
      original = files.fetch(path)
      baseline_sources[original] if original
    end

    def previous_rspec_options
      return unless @originals.key?(".rspec")
      # Blobs are read as bytes. Match the encoding of Git paths and File.read.
      baseline_sources.fetch(".rspec").dup.force_encoding(Encoding.default_external)
    end

    def previous_sources(layout: self.layout)
      baseline_sources.except(".rspec").select { |path, _source| layout.source?(path) }
    end

    def layout(configured_roots: nil, refresh: false, paths: nil, current_paths: nil)
      configured_roots ||= @configured_roots || []
      key = configured_roots.uniq.sort.freeze
      @layouts ||= {}
      if refresh || !@layouts.key?(key)
        @layouts[key] = ProjectLayout.new(root, paths: paths, current_paths: current_paths,
          configured_roots: key, changed_paths: @paths)
      end
      @configured_roots = key
      @layouts[key]
    end

    def layout_inputs
      sets = input_paths
      layout(refresh: true, paths: sets.values.flatten,
        current_paths: sets.values_at(:tracked, :untracked).flatten)
      sets
    end

    def head
      @head ||= current_head
    end

    def current_head
      git("rev-parse", "HEAD").strip
    end

    def repository_digest
      @repository_digest ||= begin
        remote = git("config", "--get", "remote.origin.url").strip
        path = remote[%r{(?:github\.com[:/])([^/]+/[^/]+?)(?:\.git)?\z}i, 1]
        Digest::SHA256.hexdigest(path.downcase) if path
      end
    rescue ArgumentError
      nil
    end

    def input_paths
      prefix = git("rev-parse", "--show-prefix").chomp
      {baseline: baseline_paths(prefix),
       tracked: project_paths(git("ls-files", "--full-name", "-z"), prefix),
       untracked: project_paths(git("ls-files", "--full-name", "--others", "--exclude-standard", "-z"), prefix)}
    end

    def state_scope
      common = git("rev-parse", "--git-common-dir").chomp
      {project: File.expand_path(common, root), worktree: git("rev-parse", "--absolute-git-dir").chomp}
    end

    def baseline_policy(path, max_bytes:)
      entry = git("--literal-pathspecs", "ls-tree", "-z", base, "--", path).split("\0").first
      return if entry.nil?
      metadata, = entry.split("\t", 2)
      mode, type, oid = metadata.split
      raise ArgumentError, "Policy in the trusted base must be a regular file" unless type == "blob" && %w[100644 100755].include?(mode)
      size = Integer(git("cat-file", "-s", oid))
      raise ArgumentError, "ActiveImpact policy exceeds #{max_bytes} bytes" if size > max_bytes
      git("cat-file", "blob", oid)
    end

    private

    def baseline_sources
      @baseline_sources ||= read_blobs
    end

    def baseline_paths(prefix)
      key = [root, base, prefix]
      if @baseline_paths_key != key
        @baseline_paths = project_paths(git("ls-tree", "-r", "--name-only", "-z", "--full-tree", base), prefix)
        @baseline_paths_key = key.map { |value| value.dup.freeze }.freeze
      end
      @baseline_paths.map(&:dup)
    end

    def git(*args, input: "")
      output, error, status = Open3.capture3("git", "--no-optional-locks", *args, chdir: root, stdin_data: input)
      raise ArgumentError, "git #{args.first} failed: #{error.strip}" unless status.success?
      output
    end

    def default_ref
      %w[origin/main main].find do |ref|
        system("git", "rev-parse", "--verify", "--quiet", "#{ref}^{commit}",
          chdir: root, out: File::NULL, err: File::NULL)
      end || "HEAD"
    end

    def resolve(ref)
      git("rev-parse", "--verify", "--end-of-options", "#{ref}^{commit}").strip
    rescue ArgumentError => error
      raise ArgumentError, "Cannot resolve base #{ref.inspect}. #{error.message}"
    end

    def collect
      fields = git("diff", "--relative", "--no-ext-diff", "--raw", "--no-abbrev", "-z", "--find-renames", base, "--", ".").split("\0")
      until fields.empty?
        header, path = fields.shift(2)
        mode, _, oid, _, status = header.split
        raise ArgumentError, "Unmerged path: #{path}" if status == "U"
        destination = status.start_with?("R") ? fields.shift : path
        paths.push(path, destination)
        if mode.start_with?(":100")
          @previous_paths << path
          @originals[path] = oid if path.end_with?(".rb") || path == ".rspec"
        end
        files[destination] = (status == "A") ? nil : path unless status == "D"
      end
      collect_untracked
      @paths = paths.uniq.sort
    end

    def collect_untracked
      git("ls-files", "-z", "--others", "--exclude-standard", "--", ".").split("\0").each do |path|
        files[path] = previous_paths.include?(path) ? path : nil
        paths << path
      end
    end

    def project_paths(output, prefix)
      output.split("\0").filter_map do |path|
        next unless prefix.empty? || path.start_with?(prefix)
        prefix.empty? ? path : path.delete_prefix(prefix)
      end
    end

    # Read the baseline in one process. Only object IDs cross the line-oriented protocol.
    def read_blobs
      return {} if @originals.empty?
      output = git("cat-file", "--batch", input: @originals.values.join("\n") + "\n")
      stream = StringIO.new(output.b)
      @originals.to_h do |path, oid|
        actual, type, size = stream.readline.split
        raise ArgumentError, "Missing baseline for #{path}" unless actual == oid && type == "blob"
        source = stream.read(Integer(size))
        stream.getc
        [path, source]
      end
    end
  end
end
