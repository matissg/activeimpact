# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"
require "tempfile"
require "time"
require_relative "../project_files"

module ActiveImpact
  class Verification::StateStore
    SCHEMA_VERSION = 1
    private_constant :SCHEMA_VERSION
    attr_reader :path

    def initialize(project_id, worktree_id, root:)
      return unless project_id && worktree_id
      @root = File.realpath(root)
      @directory = File.join(File.realpath(Dir.tmpdir), "activeimpact", "verification", project_id)
      @path = File.join(@directory, "#{worktree_id}.json")
      @directory = nil if inside_project?(@path)
    rescue SystemCallError
      @directory = nil
    end

    def write(state)
      return false unless @directory
      return false if ProjectFiles.symlink?(File::SEPARATOR, @directory)
      FileUtils.mkdir_p(@directory, mode: 0o700)
      @directory = File.realpath(@directory)
      return false if inside_project?(@directory)
      @path = File.join(@directory, File.basename(@path))
      payload = {schema_version: SCHEMA_VERSION, observed_at: Time.now.utc.iso8601(6)}.merge(state)
      atomic_write(JSON.generate(payload))
      true
    end

    private

    def inside_project?(path)
      expanded = File.expand_path(path)
      expanded == @root || expanded.start_with?("#{@root}/")
    end

    def atomic_write(contents)
      Tempfile.create([".activeimpact-", ".json"], @directory, mode: 0o600) do |file|
        file.write(contents)
        file.flush
        file.fsync
        File.rename(file.path, @path)
      end
    end
  end
end
