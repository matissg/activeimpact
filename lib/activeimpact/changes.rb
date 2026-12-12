# frozen_string_literal: true

require "open3"
require "stringio"

module ActiveImpact
  class Changes
    attr_reader :root, :base, :files, :paths

    def initialize(root: ".", base: nil)
      @root = File.realpath(root)
      @base = git("merge-base", "HEAD", resolve(base || default_ref)).strip
      @files = {}
      @originals = {}
      @paths = []
      collect
    end

    def previous(path)
      original = files.fetch(path)
      previous_sources[original] if original
    end

    def previous_sources
      @previous_sources ||= read_blobs
    end

    private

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
        @originals[path] = oid if mode.start_with?(":100") && ruby_source?(path)
        files[destination] = (status == "A") ? nil : path unless status == "D"
      end
      collect_untracked
      @paths = paths.uniq.sort
    end

    def collect_untracked
      git("ls-files", "-z", "--others", "--exclude-standard", "--", ".").split("\0").each do |path|
        files[path] = @originals.key?(path) ? path : nil
        paths << path
      end
    end

    def ruby_source?(path)
      path.start_with?("app/", "lib/") && path.end_with?(".rb")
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
