#!/usr/bin/env ruby
# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "rspec/core"
require "shellwords"
require "tmpdir"

module ActiveImpactParallelRSpec
  DEFAULT_WORKERS = 3
  FULL_SUITE_OPTIONS = %i[libs requires order formatters color color_mode tty full_backtrace profile_examples].freeze
  SUPPORTED_WORKERS = [1, 2, 3].freeze
  TIMING_PATH = "spec/support/rspec_timings.json"
  FORMATTER_PATH = File.expand_path("parallel_rspec_progress_formatter.rb", __dir__)

  def self.worker_count(value = ENV.fetch("ACTIVEIMPACT_RSPEC_WORKERS", DEFAULT_WORKERS.to_s))
    count = Integer(value.to_s, 10)
    return count if SUPPORTED_WORKERS.include?(count)
    raise ArgumentError
  rescue ArgumentError, TypeError
    raise ArgumentError, "ACTIVEIMPACT_RSPEC_WORKERS must be 1, 2, or 3 (got #{value.inspect})"
  end

  def self.seed(value = ENV["ACTIVEIMPACT_RSPEC_SEED"])
    return if value.nil? || value.to_s.empty?
    Integer(value.to_s, 10)
  rescue ArgumentError, TypeError
    raise ArgumentError, "ACTIVEIMPACT_RSPEC_SEED must be an integer (got #{value.inspect})"
  end

  def self.full_suite_options(root)
    raise "use bundle exec rake spec for focused runs" if ENV["SPEC"]
    validate_options(ENV.fetch("SPEC_OPTS", "").shellsplit, "SPEC_OPTS")
    %w[.rspec .rspec-local].flat_map do |name|
      path = File.join(root, name)
      next [] unless File.file?(path)
      tokens = File.readlines(path).reject { |line| line.lstrip.start_with?("#") }.flat_map(&:shellsplit)
      validate_options(tokens, name)
    end
  end

  def self.validate_options(tokens, source)
    options = RSpec::Core::Parser.parse(tokens, source)
    return tokens if options.delete(:files_or_directories_to_run).empty? && (options.keys - FULL_SUITE_OPTIONS).empty?
    raise ArgumentError, "Rake requires an unfiltered full suite. Remove unsupported options from #{source} " \
      "or use bundle exec rake spec for focused runs."
  end

  def self.run_serial(seed)
    spec_opts = ENV["SPEC_OPTS"]
    options = full_suite_options(Dir.pwd)
    options.concat(["--seed", seed.to_s]) if seed
    RSpec.configuration.fail_if_no_examples = true
    RSpec::Core::Runner.trap_interrupt
    config = RSpec::Core::ConfigurationOptions.new(["--options", File::NULL, *options, "--", "spec"])
    # RSpec has consumed SPEC_OPTS. Nested RSpec processes need their own formatters and output files.
    ENV.delete("SPEC_OPTS")
    RSpec::Core::Runner.new(config).run($stderr, $stdout)
  rescue ArgumentError => error
    abort error.message
  ensure
    ENV["SPEC_OPTS"] = spec_opts
  end

  def self.worker_environment(root:, name:, home:, temp:)
    environment = ENV.to_h.reject do |key, _|
      key.start_with?("BUNDLE_", "BUNDLER_") ||
        %w[RUBYOPT RUBYLIB SPEC_OPTS ACTIVEIMPACT_RSPEC_WORKERS ACTIVEIMPACT_RSPEC_SEED].include?(key)
    end
    environment.merge("HOME" => home, "TMPDIR" => temp, "TMP" => temp, "TEMP" => temp,
      "BUNDLE_GEMFILE" => File.join(root, "Gemfile"), "BUNDLE_FROZEN" => "true",
      "BUNDLE_USER_HOME" => home, "BUNDLE_APP_CONFIG" => File.join(home, ".bundle"),
      "BUNDLE_USER_CACHE" => File.join(home, "cache"), "BUNDLE_USER_CONFIG" => File.join(home, "config"),
      "BUNDLE_USER_PLUGIN" => File.join(home, "plugins"), "ACTIVEIMPACT_RSPEC_WORKER_ID" => name,
      "ACTIVEIMPACT_RSPEC_STATUS_PATH" => File.join(home, ".rspec_status"))
  end

  def self.rspec_command(report:, files:, options_file:, seed:, discovery: false)
    args = ["--options", options_file, "--format", "json", "--out", report, "--require", FORMATTER_PATH]
    args.concat(["--format", "ActiveImpactParallelRSpec::ProgressFormatter"]) unless discovery
    args << "--dry-run" if discovery
    args.concat(["--seed", seed.to_s]) if seed
    [bundle_executable, "exec", "rspec", *args, *files]
  end

  def self.bundle_executable
    ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |directory| File.join(directory, "bundle") }
      .find { |path| File.executable?(path) } || raise("Bundler executable unavailable on PATH")
  end
end

module ActiveImpactParallelRSpec::Partition
  NEW_FILE_SECONDS = 1.0

  def self.split(files, costs, worker_count: ActiveImpactParallelRSpec::DEFAULT_WORKERS)
    raise ArgumentError, "RSpec file list must be nonempty and unique" if files.empty? || files.uniq != files
    count = [ActiveImpactParallelRSpec.worker_count(worker_count), files.size].min
    partitions, loads = Array.new(count) { [] }, Array.new(count, 0.0)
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
    valid = partitions.any? && partitions.none?(&:empty?) && flattened.uniq == flattened &&
      flattened.sort_by(&:b) == files.sort_by(&:b)
    raise ArgumentError, "RSpec partition has duplicate, omitted, or empty workers" unless valid
  end
end

class ActiveImpactParallelRSpec::Runner
  def initialize(root: Dir.pwd, seed: nil, workers: nil, output: $stdout, error: $stderr)
    @requested_root, @seed, @output, @error = root, seed || ActiveImpactParallelRSpec.seed, output, error
    @worker_count = ActiveImpactParallelRSpec.worker_count(workers || ENV.fetch(
      "ACTIVEIMPACT_RSPEC_WORKERS", ActiveImpactParallelRSpec::DEFAULT_WORKERS.to_s
    ))
    @workspace = @worker_runner = nil
    @status = 1
  end

  def run
    begin
      run_suite
    rescue Interrupt
      @error.puts "Parallel RSpec interrupted."
      @status = 130
    rescue => error
      @error.puts "Parallel RSpec failed: #{error.message}"
      @status = 1
    ensure
      @status = 1 unless cleanup
    end
    @status
  end

  private

  def project_root
    output, error, status = Open3.capture3("git", "rev-parse", "--show-toplevel", chdir: @requested_root)
    raise(error.empty? ? "Not a Git project" : error) unless status.success?
    File.realpath(output.strip)
  end

  def prepare(root)
    options = ActiveImpactParallelRSpec.full_suite_options(root)
    files = Dir.glob(File.join(root, "spec", "**", "*_spec.rb"))
    raise "RSpec paths must be regular files" if files.any? { |file| File.symlink?(file) || !File.file?(file) }
    @files = files.map { |file| file.delete_prefix("#{root}/") }.sort_by(&:b)
    @costs = timing_costs(root)
    @partitions = ActiveImpactParallelRSpec::Partition.split(@files, @costs, worker_count: @worker_count)
    @workspace = Dir.mktmpdir("activeimpact-rspec-", "/tmp")
    raise "temporary workspace is inside the project" if @workspace.start_with?("#{root}/")
    @options_file = File.join(@workspace, "rspec.options")
    File.write(@options_file, options.shelljoin)
  end

  def run_suite
    root = project_root
    @initial_tree = tree_digest(root)
    prepare(root)
    @expected_examples = discover_examples(root)
    @output.puts("Running #{@expected_examples.size} examples across #{@partitions.size} workers.")
    @worker_runner = ActiveImpactParallelRSpec::Workers.new(root: root, partitions: @partitions, costs: @costs,
      expected_examples: @expected_examples, options_file: @options_file, workspace: @workspace,
      seed: @seed, output: @output, error: @error)
    @status = @worker_runner.run
    verify_tree(root)
  end

  def timing_costs(root)
    path = File.join(root, ActiveImpactParallelRSpec::TIMING_PATH)
    return {} unless File.file?(path)
    costs = JSON.parse(File.read(path))
    raise "RSpec timings must be an object" unless costs.is_a?(Hash)
    costs.to_h do |file, seconds|
      value = Float(seconds)
      raise "invalid timing for #{file}" unless file.start_with?("spec/") && value.finite? && value >= 0
      [file, value]
    end
  end

  def discover_examples(root)
    home, temp = worker_directories("discovery")
    report = File.join(@workspace, "discovery.json")
    environment = ActiveImpactParallelRSpec.worker_environment(root: root, name: "discovery", home: home, temp: temp)
    command = ActiveImpactParallelRSpec.rspec_command(report: report, files: @files, options_file: @options_file,
      seed: @seed, discovery: true)
    output, error, status = Open3.capture3(environment, *command,
      chdir: root, unsetenv_others: true)
    @output.write(output)
    @error.write(error)
    raise "RSpec example discovery failed" unless status.success?
    examples = ActiveImpactParallelRSpec::Report.expected_examples(report)
    raise "RSpec discovery found no examples; refusing an empty run" if examples.empty?
    examples
  end

  def worker_directories(name)
    home, temp = %W[home-#{name} temp-#{name}].map { |directory| File.join(@workspace, directory) }
    FileUtils.mkdir_p([home, temp])
    [home, temp]
  end

  def verify_tree(root)
    return if tree_digest(root) == @initial_tree
    @error.puts "Parallel RSpec inputs changed during execution; this result does not qualify the current worktree."
    @status = 1
  end

  def tree_digest(root)
    paths = git(root, "ls-files", "--cached", "--others", "--exclude-standard", "-z").split("\0").sort_by(&:b)
    identities = paths.map { |path| file_identity(root, path) }
    Digest::SHA256.hexdigest([git(root, "rev-parse", "HEAD").strip,
      git(root, "diff", "--cached", "--binary"), identities.join("\0")].join("\0"))
  end

  def file_identity(root, path)
    file = File.join(root, path)
    stat = File.lstat(file)
    content = stat.symlink? ? File.readlink(file) : Digest::SHA256.file(file).hexdigest
    [path, stat.mode, content].join("\0")
  rescue Errno::ENOENT
    [path, "missing"].join("\0")
  end

  def git(root, *args)
    output, error, status = Open3.capture3("git", *args, chdir: root)
    raise(error.empty? ? output : error) unless status.success?
    output
  end

  def cleanup
    @worker_runner&.terminate
    FileUtils.remove_entry(@workspace) if @workspace && File.exist?(@workspace)
    true
  rescue SystemCallError => error
    @error.puts "Parallel RSpec cleanup failed: #{error.message}"
    false
  end
end

module ActiveImpactParallelRSpec::Report
  def self.expected_examples(path)
    report = JSON.parse(File.read(path))
    raise "RSpec discovery report is invalid" unless report.is_a?(Hash)
    examples = report.fetch("examples")
    summary = report.fetch("summary")
    valid = examples.is_a?(Array) && summary.is_a?(Hash) && summary["example_count"] == examples.size
    raise "RSpec discovery report is incomplete" unless valid
    records = examples.map do |example|
      valid = example.is_a?(Hash) && example["id"].is_a?(String) && example["file_path"].is_a?(String)
      raise "RSpec discovery returned an invalid example" unless valid
      {id: example.fetch("id"), file_path: normalized_path(example.fetch("file_path"))}
    end
    raise "RSpec discovery returned duplicate example IDs" unless records.map { |row| row[:id] }.uniq.size == records.size
    records
  rescue Errno::ENOENT, JSON::ParserError, KeyError, TypeError => error
    raise "Could not read RSpec discovery report: #{error.message}"
  end

  def self.write(workers, partitions, expected_examples, output, error)
    examples = []
    valid = true
    workers.each do |worker|
      expected = expected_examples.select { |example| partitions.fetch(worker.fetch(:index)).include?(example[:file_path]) }
      valid = valid_worker?(worker, partitions.fetch(worker.fetch(:index)), expected, examples, error) && valid
    end
    valid = verify_all_examples(examples, expected_examples, error) && valid
    failures = examples.select { |example| example["status"] == "failed" }
    pending = examples.count { |example| example["status"] == "pending" }
    output.puts "#{examples.size} examples, #{failures.size} failures, #{pending} pending across #{workers.size} workers"
    valid ? 0 : 1
  end

  def self.valid_worker?(worker, files, expected, examples, error)
    report = read_report(worker.fetch(:report), error)
    valid = report && valid_examples?(report, report["examples"], files, expected)
    examples.concat(report.fetch("examples")) if valid
    report_examples = report["examples"] if report.is_a?(Hash)
    report_examples = [] unless report_examples.is_a?(Array)
    report_examples.select { |example| example.is_a?(Hash) && example["status"] == "failed" }
      &.each { |example| print_failure(worker, example, error) }
    report_error(worker, error) unless worker[:status]&.success?
    error.puts "Worker #{worker.fetch(:index) + 1} reported an invalid or incomplete example list." unless valid
    failures = report.dig("summary", "failure_count") if valid
    error.puts "Worker #{worker.fetch(:index) + 1} reported failing examples." if valid && failures.positive?
    worker[:status]&.success? && valid && failures.zero?
  end

  def self.valid_examples?(report, examples, files, expected)
    return false unless report.is_a?(Hash) && examples.is_a?(Array)
    summary = report["summary"]
    return false unless summary.is_a?(Hash)
    failures = examples.count { |example| example.is_a?(Hash) && example["status"] == "failed" }
    pending = examples.count { |example| example.is_a?(Hash) && example["status"] == "pending" }
    return false unless summary["example_count"] == examples.size && summary["failure_count"] == failures &&
      summary["pending_count"] == pending
    return false unless examples.all? do |example|
      example.is_a?(Hash) && example["id"].is_a?(String) &&
        example["file_path"].is_a?(String) && %w[passed failed pending].include?(example["status"]) &&
        files.include?(normalized_path(example["file_path"]))
    end
    actual = examples.map { |example| example["id"] }
    actual.uniq.size == actual.size && actual.sort == expected.map { |row| row[:id] }.sort
  end

  def self.verify_all_examples(actual, expected, error)
    return true if actual.map { |example| example["id"] }.sort == expected.map { |row| row[:id] }.sort
    error.puts "Parallel RSpec results omitted or added example IDs compared with independent discovery."
    false
  end

  def self.read_report(path, error)
    JSON.parse(File.read(path))
  rescue Errno::ENOENT, JSON::ParserError => exception
    error.puts "Could not read worker report: #{exception.message}"
    nil
  end

  def self.report_error(worker, error)
    status = worker[:status]
    outcome = if status.nil?
      "no exit status"
    elsif status.signaled?
      "signal #{status.termsig}"
    else
      "exit #{status.exitstatus}"
    end
    error.puts "Worker #{worker.fetch(:index) + 1} failed (#{outcome})."
  end

  def self.print_failure(worker, example, error)
    exception = example["exception"]
    detail = exception.is_a?(Hash) ? [exception["class"], exception.fetch("message", "").to_s.lines.first.to_s.chomp[0, 300]].compact.join(": ") : "example failed"
    error.puts "Worker #{worker.fetch(:index) + 1}: #{example.fetch("id")} — #{detail}"
  end

  def self.normalized_path(path)
    path.to_s.delete_prefix("./")
  end
end

class ActiveImpactParallelRSpec::Workers
  def initialize(root:, partitions:, costs:, expected_examples:, options_file:, workspace:, seed:, output:, error:)
    @root, @partitions, @costs, @expected_examples = root, partitions, costs, expected_examples
    @options_file, @workspace, @seed, @output, @error = options_file, workspace, seed, output, error
    @processes = []
  end

  def run
    spawn_workers
    wait_for_workers
    ActiveImpactParallelRSpec::Report.write(@processes, @partitions, @expected_examples, @output, @error)
  ensure
    terminate
    close_streams
  end

  def terminate
    active = @processes.select { |worker| worker[:status].nil? }
    active.each { |worker| signal_worker(worker, "TERM") }
    stop_after_grace(active)
  end

  private

  def spawn_workers
    @partitions.each_with_index do |files, index|
      @output.puts "Worker #{index + 1} starting · #{files.size} files · estimated #{format_seconds(files.sum { |file| @costs.fetch(file, ActiveImpactParallelRSpec::Partition::NEW_FILE_SECONDS) })} s"
      @output.flush
      @processes << spawn_worker(index, files)
    end
  end

  def spawn_worker(index, files)
    worker, streams, environment, command = prepare_worker(index, files)
    worker[:pid] = Process.spawn(environment, *command, chdir: @root,
      out: streams[1], err: streams[3], pgroup: true, unsetenv_others: true)
    streams.values_at(1, 3).each(&:close)
    worker
  rescue
    kill_worker_group(worker[:pid]) if worker&.key?(:pid)
    close_worker_streams(streams)
    raise
  end

  def prepare_worker(index, files)
    streams = worker_streams
    home, temp = %W[home-#{index + 1} temp-#{index + 1}].map { |name| File.join(@workspace, name) }
    FileUtils.mkdir_p([home, temp])
    report = File.join(@workspace, "worker-#{index + 1}-report.json")
    environment = ActiveImpactParallelRSpec.worker_environment(root: @root, name: (index + 1).to_s,
      home: home, temp: temp)
    command = ActiveImpactParallelRSpec.rspec_command(report: report, files: files,
      options_file: @options_file, seed: @seed)
    worker = {index: index, status: nil, files: files, report: report, stdout_reader: streams[0],
              stderr_reader: streams[2], started_at: Process.clock_gettime(Process::CLOCK_MONOTONIC)}
    [worker, streams, environment, command]
  rescue
    close_worker_streams(streams)
    raise
  end

  def worker_streams
    stdout_reader, stdout_writer = IO.pipe
    stderr_reader, stderr_writer = IO.pipe
    [stdout_reader, stdout_writer, stderr_reader, stderr_writer]
  rescue
    [stdout_reader, stdout_writer, stderr_reader, stderr_writer].compact.each(&:close)
    raise
  end

  def kill_worker_group(pid)
    Process.kill("KILL", -pid)
    Process.wait(pid)
  rescue Errno::ECHILD, Errno::ESRCH
    nil
  end

  def close_worker_streams(streams)
    streams&.each { |stream| stream.close unless stream.closed? }
  end

  def wait_for_workers
    loop do
      streams = open_streams
      ready = IO.select(streams, nil, nil, 0.1)&.first || []
      ready.each { |io| stream(io, worker_for(io)) }
      reap_workers
      break if @processes.all? { |worker| worker[:status] } && open_streams.empty?
    end
  end

  def open_streams
    @processes.flat_map { |worker| [worker[:stdout_reader], worker[:stderr_reader]] }.compact
  end

  def worker_for(io)
    @processes.find { |worker| [worker[:stdout_reader], worker[:stderr_reader]].include?(io) }
  end

  def stream(io, worker)
    chunk = io.read_nonblock(16_384)
    stdout = (io == worker[:stdout_reader])
    target = stdout ? @output : @error
    target.write(chunk)
    target.flush
  rescue IO::WaitReadable
    nil
  rescue EOFError
    io.close
    worker[:stdout_reader] = nil if io == worker[:stdout_reader]
    worker[:stderr_reader] = nil if io == worker[:stderr_reader]
  end

  def reap_workers
    @processes.each do |worker|
      next if worker[:status]
      pid, status = Process.wait2(worker[:pid], Process::WNOHANG)
      next unless pid
      worker[:status] = status
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - worker[:started_at]
      @output.puts "Worker #{worker[:index] + 1} finished in #{format_seconds(elapsed)} s (exit #{status.exitstatus || status.termsig})."
      @output.flush
    end
  end

  def format_seconds(seconds)
    format("%.1f", seconds)
  end

  def stop_after_grace(active)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    while active.any? { |worker| worker[:status].nil? } && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      active.each { |worker| reap_nonblocking(worker) }
      sleep 0.05
    end
    active.each { |worker| signal_worker(worker, "KILL") if worker[:status].nil? }
    active.each { |worker| reap_worker(worker) if worker[:status].nil? }
  end

  def signal_worker(worker, signal)
    Process.kill(signal, -worker.fetch(:pid))
  rescue Errno::ESRCH
    nil
  end

  def reap_nonblocking(worker)
    _pid, worker[:status] = Process.wait2(worker[:pid], Process::WNOHANG)
  rescue Errno::ECHILD
    nil
  end

  def reap_worker(worker)
    _pid, worker[:status] = Process.wait2(worker[:pid])
  rescue Errno::ECHILD
    nil
  end

  def close_streams
    @processes.each do |worker|
      %i[stdout_reader stderr_reader].each do |key|
        worker[key]&.close unless worker[key]&.closed?
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  options = {}
  OptionParser.new { |parser| parser.on("--seed N", Integer) { |seed| options[:seed] = seed } }.parse!
  abort "Unexpected arguments: #{ARGV.join(" ")}" unless ARGV.empty?
  exit ActiveImpactParallelRSpec::Runner.new(seed: options[:seed]).run
end
