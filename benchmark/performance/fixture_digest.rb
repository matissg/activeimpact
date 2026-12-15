# frozen_string_literal: true

require "digest"
require "json"
require "open3"

module ActiveImpactBenchmark
  class FixtureDigest
    def self.call(root)
      new(root).call
    end

    def initialize(root)
      @root = File.expand_path(root)
    end

    def call
      revision, _, status = Open3.capture3("git", "-C", @root, "rev-parse", "HEAD")
      raise ArgumentError, "Fixture must be a Git worktree: #{@root}" unless status.success?
      {revision: revision.strip, digest: Digest::SHA256.hexdigest(JSON.generate(files))}
    end

    private

    def files
      Dir.glob(File.join(@root, "**/*"), File::FNM_DOTMATCH).sort.filter_map do |path|
        next if path.start_with?(File.join(@root, ".git"))
        stat = File.lstat(path)
        next unless stat.file? || stat.symlink?
        content = stat.symlink? ? File.readlink(path) : File.binread(path)
        [path.delete_prefix("#{@root}/"), stat.mode & 0o777, Digest::SHA256.hexdigest(content)]
      end
    end
  end
end
