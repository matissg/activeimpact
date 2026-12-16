# frozen_string_literal: true

require "open3"
require "fileutils"
require "pathname"

module ActiveImpactRegression
  DETERMINISTIC_ENV = {
    "GIT_CONFIG_NOSYSTEM" => "1",
    "GIT_CONFIG_GLOBAL" => "/dev/null",
    "GIT_TERMINAL_PROMPT" => "0",
    "SPEC_OPTS" => nil,
    "RSPEC_OPTS" => nil
  }.freeze
  private_constant :DETERMINISTIC_ENV

  class ScenarioWorkspace
    def initialize(repository_root:, workspace:, sequence:)
      @fixture_root = File.join(repository_root, "benchmark/fixtures")
      @workspace = workspace
      @sequence = sequence
    end

    def prepare(scenario)
      baseline = baseline(scenario)
      selected, full = %w[selected full].map { |name| clone(baseline, name) }
      roots = [selected, full].map { |root| project_root(root, scenario) }
      apply_scenario(roots, scenario)
      ensure_equivalent!(*roots)
      roots
    end

    private

    def baseline(scenario)
      root = File.join(@workspace, "#{@sequence}-base")
      FileUtils.mkdir_p(root)
      fixture = safe_path(@fixture_root, scenario.fetch("fixture"))
      FileUtils.cp_r(File.join(fixture, "."), root)
      write_files(root, scenario.fetch("baseline_writes", {}))
      initialize_git(root)
      root
    end

    def initialize_git(root)
      git(root, "init", "-q")
      git(root, "add", "--all")
      git(root, "-c", "user.name=ActiveImpact Benchmark", "-c", "user.email=benchmark@example.invalid",
        "commit", "-qm", "fixture baseline", env: commit_time)
    end

    def clone(baseline, name)
      destination = File.join(@workspace, "#{@sequence}-#{name}")
      git(@workspace, "clone", "--quiet", "--shared", baseline, destination)
      destination
    end

    def project_root(repository, scenario)
      safe_path(repository, scenario.fetch("root"), allow_root: true)
    end

    def apply_scenario(roots, scenario)
      roots.each do |project|
        write_files(project, scenario.fetch("writes"))
        scenario.fetch("deletes").each { |path| FileUtils.rm_f(safe_path(project, path)) }
        git(project, "add", "--all")
      end
    end

    def write_files(root, files)
      files.each { |path, content| write(root, path, content) }
    end

    def write(root, path, content)
      destination = safe_path(root, path)
      FileUtils.mkdir_p(File.dirname(destination))
      File.write(destination, content)
    end

    def safe_path(root, relative, allow_root: false)
      path = Pathname.new(relative)
      raise "fixture paths must be relative" if path.absolute? || path.each_filename.include?("..")
      base = File.realpath(root)
      destination = File.expand_path(path, base)
      raise "fixture path cannot name its root" if destination == base && !allow_root
      path.each_filename do |part|
        base = File.join(base, part)
        raise "fixture path crosses a symlink" if File.symlink?(base)
      end
      destination
    end

    def ensure_equivalent!(selected, full)
      raise "selected and full fixture HEAD differ" unless git(selected, "rev-parse", "HEAD") == git(full, "rev-parse", "HEAD")
      raise "selected and full fixture index differs" unless git(selected, "write-tree") == git(full, "write-tree")
    end

    def commit_time
      {"GIT_AUTHOR_DATE" => "2000-01-01T00:00:00Z", "GIT_COMMITTER_DATE" => "2000-01-01T00:00:00Z"}
    end

    def git(root, *args, env: {})
      stdout, stderr, status = Open3.capture3(DETERMINISTIC_ENV.merge(env), "git", "--no-optional-locks", *args, chdir: root)
      raise "git #{args.first} failed: #{stderr.strip}" unless status.success?
      stdout.strip
    end
  end
end
