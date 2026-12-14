#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "optparse"
require "tmpdir"

module ActiveImpactParallelRSpec
end

module ActiveImpactParallelRSpec::Partition
  WORKER_COUNT = 2
  # shortcut: new specs get 1s until the timing manifest is refreshed, when their measured setup cost is known.
  NEW_FILE_SECONDS = 1.0

  def self.split(files, costs)
    raise ArgumentError, "RSpec file list must be nonempty and unique" if files.empty? || files.uniq != files
    partitions, loads = Array.new(WORKER_COUNT) { [] }, Array.new(WORKER_COUNT, 0.0)
    files.sort_by { |file| [-costs.fetch(file, NEW_FILE_SECONDS), file.b] }.each do |file|
      index = loads.each_index.min_by { |worker| [loads[worker], worker] }
      partitions[index] << file
      loads[index] += costs.fetch(file, NEW_FILE_SECONDS)
    end
    validate!(files, partitions)
    partitions
  end

  def self.validate!(files, partitions)
    flattened = partitions.flatten
    valid = partitions.size == WORKER_COUNT && partitions.none?(&:empty?) && flattened.uniq == flattened &&
      flattened.sort_by(&:b) == files.sort_by(&:b)
    raise ArgumentError, "RSpec partition has duplicate, omitted, or empty workers" unless valid
  end
end

class ActiveImpactParallelRSpec::Runner
  TIMING_PATH = "spec/support/rspec_timings.json"

  def initialize(root: Dir.pwd, seed: nil, output: $stdout, error: $stderr)
    @requested_root, @seed, @output, @error = root, seed, output, error
    @worktrees, @processes = [], []
    @status = 1
  end

  def run
    root = nil
    begin
      root = project_root
      ensure_clean(root)
      prepare(root)
      @status = execute
    rescue Interrupt
      @error.puts "Parallel RSpec interrupted."
      @status = 130
    rescue => error
      @error.puts "Parallel RSpec failed: #{error.message}"
      @status = 1
    ensure
      @status = 1 unless cleanup(root)
    end
    @status
  end

  private

  def project_root
    output, error, status = Open3.capture3("git", "rev-parse", "--show-toplevel", chdir: @requested_root)
    raise error unless status.success?
    File.realpath(output.strip)
  end

  def ensure_clean(root)
    status = git(root, "status", "--porcelain", "--untracked-files=all")
    raise "commit the candidate tree before creating isolated workers" unless status.empty?
  end

  def prepare(root)
    entries = Dir.glob(File.join(root, "spec", "**", "*_spec.rb"))
    raise "RSpec paths must be regular files" if entries.any? { |file| File.symlink?(file) || !File.file?(file) }
    files = entries.map { |file| file.delete_prefix("#{root}/") }
    raise "no RSpec files found" if files.empty?
    @partitions = ActiveImpactParallelRSpec::Partition.split(files.sort_by(&:b), timing_costs(root))
    @workspace = Dir.mktmpdir("activeimpact-parallel-rspec-")
    raise "temporary workspace is inside the project" if @workspace.start_with?("#{root}/")
    add_worktrees(root)
  end

  def timing_costs(root)
    path = File.join(root, TIMING_PATH)
    return {} unless File.file?(path)
    costs = JSON.parse(File.read(path))
    raise "RSpec timings must be an object" unless costs.is_a?(Hash)
    costs.each do |file, seconds|
      value = Float(seconds)
      raise "invalid timing for #{file}" unless file.start_with?("spec/") && value.finite? && value >= 0
    end
    costs.transform_values { |seconds| Float(seconds) }
  end

  def add_worktrees(root)
    @partitions.each_index do |index|
      path = File.join(@workspace, "worker-#{index + 1}")
      git(root, "worktree", "add", "--quiet", "--detach", path, "HEAD")
      @worktrees << path
    end
  end

  def execute
    @worker_runner = ActiveImpactParallelRSpec::Workers.new(worktrees: @worktrees, partitions: @partitions,
      workspace: @workspace, seed: @seed, output: @output, error: @error)
    @worker_runner.run
  end

  def cleanup(root)
    @worker_runner&.terminate
    removed = remove_worktrees(root)
    FileUtils.remove_entry(@workspace) if @workspace && File.exist?(@workspace)
    prune_worktrees(root) if root && !removed
    removed
  rescue SystemCallError => error
    @error.puts "Parallel RSpec cleanup failed: #{error.message}"
    false
  end

  def remove_worktrees(root)
    return true unless root
    removed = true
    @worktrees.each do |path|
      _output, error, status = Open3.capture3("git", "worktree", "remove", "--force", path, chdir: root)
      @error.puts "Could not remove worker worktree: #{error}" unless status.success?
      removed &&= status.success?
    end
    removed
  end

  def prune_worktrees(root)
    _output, error, status = Open3.capture3("git", "worktree", "prune", "--expire=now", chdir: root)
    @error.puts "Could not prune worker worktrees: #{error}" unless status.success?
  end

  def git(root, *args)
    output, error, status = Open3.capture3("git", *args, chdir: root)
    raise(error.empty? ? output : error) unless status.success?
    output
  end
end

module ActiveImpactParallelRSpec::Report
  def self.write(workers, partitions, output, error)
    examples = []
    valid = true
    workers.each do |worker|
      logs_read = print_logs(worker, output, error)
      worker_valid = valid_worker?(worker, partitions.fetch(worker.fetch("index")), examples, error)
      valid = logs_read && worker_valid && valid
    end
    identifiers = examples.map { |example| example.fetch("id") }
    if identifiers.uniq.size != identifiers.size
      error.puts "Workers reported duplicate example IDs."
      valid = false
    end
    output.puts "#{examples.size} examples, #{examples.count { |example| example["status"] == "failed" }} failures"
    valid ? 0 : 1
  end

  def self.valid_worker?(worker, files, examples, error)
    status = worker.fetch("status")
    report = read_report(worker.fetch("report"), error)
    report_valid = report && valid_examples?(report, report["examples"], files)
    if report_valid
      examples.concat(report.fetch("examples"))
      report.fetch("examples").select { |example| example["status"] == "failed" }
        .each { |example| print_failure(worker, example, error) }
    end
    report_error(worker, error) unless status&.success?
    error.puts "Worker #{worker.fetch("index") + 1} reported failing examples." if report_valid && report.dig("summary", "failure_count").positive?
    status&.success? && report_valid && report.dig("summary", "failure_count").zero?
  end

  def self.read_report(path, error)
    JSON.parse(File.read(path))
  rescue Errno::ENOENT, JSON::ParserError => exception
    error.puts "Could not read worker report: #{exception.message}"
    nil
  end

  def self.valid_examples?(report, examples, files)
    return false unless report.is_a?(Hash) && examples.is_a?(Array)
    summary = report.fetch("summary")
    return false unless summary.is_a?(Hash)
    return false unless summary.fetch("example_count") == examples.size
    return false unless summary.fetch("failure_count") == examples.count { |example| example["status"] == "failed" }
    examples.all? do |example|
      example.is_a?(Hash) && example["id"].is_a?(String) && example["status"].is_a?(String) &&
        files.include?(example["file_path"].to_s.delete_prefix("./"))
    end && examples.map { |example| example.fetch("id") }.uniq.size == examples.size
  rescue KeyError, TypeError
    false
  end

  def self.report_error(worker, error)
    status = worker["status"]
    outcome = if status.nil?
      "no exit status"
    elsif status.signaled?
      "signal #{status.termsig}"
    else
      "exit #{status.exitstatus}"
    end
    error.puts "Worker #{worker.fetch("index") + 1} failed (#{outcome})."
    false
  end

  def self.print_failure(worker, example, error)
    exception = example["exception"]
    detail = if exception.is_a?(Hash)
      message = exception.fetch("message", "").to_s.lines.first.to_s.chomp[0, 300]
      [exception["class"], message].compact.join(": ")
    else
      "example failed"
    end
    error.puts "Worker #{worker.fetch("index") + 1}: #{example.fetch("id")} — #{detail}"
  end

  def self.print_logs(worker, output, error)
    output.write(File.read(worker.fetch("stdout")))
    error.write(File.read(worker.fetch("stderr")))
    true
  rescue Errno::ENOENT => exception
    error.puts "Could not read worker output: #{exception.message}"
    false
  end
end

class ActiveImpactParallelRSpec::Workers
  def initialize(worktrees:, partitions:, workspace:, seed:, output:, error:)
    @worktrees, @partitions, @workspace, @seed, @output, @error = worktrees, partitions, workspace, seed, output, error
    @processes = []
  end

  def run
    spawn_workers
    @processes.each { |worker| _pid, worker["status"] = Process.wait2(worker.fetch("pid")) }
    ActiveImpactParallelRSpec::Report.write(@processes, @partitions, @output, @error)
  ensure
    terminate
  end

  def terminate
    active = @processes.select { |worker| worker["status"].nil? }
    active.each { |worker| signal_worker(worker, "TERM") }
    stop_after_grace(active)
  end

  private

  def spawn_workers
    @partitions.each_with_index { |files, index| @processes << spawn_worker(index, files) }
  end

  def spawn_worker(index, files)
    home = File.join(@workspace, "home-#{index + 1}")
    temp = File.join(@workspace, "tmp-#{index + 1}")
    FileUtils.mkdir_p([home, temp])
    logs = worker_logs(index)
    pid = Process.spawn(worker_environment(index, home, temp), *rspec_command(logs.fetch("report"), files),
      chdir: @worktrees.fetch(index), out: logs.fetch("stdout"), err: logs.fetch("stderr"),
      pgroup: true, unsetenv_others: true)
    logs.merge("index" => index, "pid" => pid, "files" => files)
  end

  def worker_logs(index)
    %w[stdout stderr report].to_h do |name|
      extension = (name == "report") ? "json" : "log"
      [name, File.join(@workspace, "worker-#{index + 1}-#{name}.#{extension}")]
    end
  end

  def worker_environment(index, home, temp)
    environment = ENV.to_h.reject do |key, _value|
      key.start_with?("BUNDLE_", "BUNDLER_") || %w[RUBYOPT RUBYLIB].include?(key)
    end
    environment.merge("HOME" => home, "TMPDIR" => temp, "TMP" => temp, "TEMP" => temp,
      "BUNDLE_GEMFILE" => File.join(@worktrees.fetch(index), "Gemfile"), "BUNDLE_FROZEN" => "true",
      "BUNDLE_USER_HOME" => home, "BUNDLE_APP_CONFIG" => File.join(home, ".bundle"),
      "BUNDLE_USER_CACHE" => File.join(home, "cache"), "BUNDLE_USER_CONFIG" => File.join(home, "config"),
      "BUNDLE_USER_PLUGIN" => File.join(home, "plugins"))
  end

  def rspec_command(report, files)
    args = ["--format", "json", "--out", report]
    args.concat(["--seed", @seed.to_s]) if @seed
    [bundle_executable, "exec", "rspec", *args, *files]
  end

  def bundle_executable
    ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |directory| File.join(directory, "bundle") }
      .find { |path| File.executable?(path) } || raise("Bundler executable unavailable on PATH")
  end

  def stop_after_grace(active)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    while active.any? { |worker| worker["status"].nil? } && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      active.each { |worker| reap_nonblocking(worker) }
      sleep 0.05
    end
    active.each { |worker| signal_worker(worker, "KILL") if worker["status"].nil? }
    active.each { |worker| reap_worker(worker) if worker["status"].nil? }
  end

  def signal_worker(worker, signal)
    Process.kill(signal, -worker.fetch("pid"))
  rescue Errno::ESRCH
    nil
  end

  def reap_worker(worker)
    _pid, worker["status"] = Process.wait2(worker.fetch("pid"))
  rescue Errno::ECHILD
    nil
  end

  def reap_nonblocking(worker)
    _pid, worker["status"] = Process.wait2(worker.fetch("pid"), Process::WNOHANG)
  rescue Errno::ECHILD
    nil
  end
end

if $PROGRAM_NAME == __FILE__
  options = {}
  OptionParser.new { |parser| parser.on("--seed N", Integer) { |seed| options[:seed] = seed } }.parse!
  abort "Unexpected arguments: #{ARGV.join(" ")}" unless ARGV.empty?
  exit ActiveImpactParallelRSpec::Runner.new(seed: options[:seed]).run
end
