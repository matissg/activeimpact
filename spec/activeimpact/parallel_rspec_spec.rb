# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "shellwords"
require "stringio"
require "tmpdir"
require_relative "../../bin/agent/parallel_rspec"

RSpec.describe ActiveImpactParallelRSpec::Partition do
  let(:costs) { {"spec/slow_spec.rb" => 7.0, "spec/quick_spec.rb" => 5.0, "spec/last_spec.rb" => 3.0} }
  let(:files) { ["spec/slow_spec.rb", "spec/quick_spec.rb", "spec/new_spec.rb", "spec/last_spec.rb"] }

  it "balances measured costs deterministically and includes unmeasured files" do
    weighted_files = files + ["spec/unmeasured_spec.rb"]
    weighted_costs = costs.merge("spec/new_spec.rb" => 0.0)
    partitions = described_class.split(weighted_files, weighted_costs, worker_count: 2)

    expect(partitions).to eq([%w[spec/slow_spec.rb spec/unmeasured_spec.rb spec/new_spec.rb], %w[spec/quick_spec.rb spec/last_spec.rb]])
    expect(partitions.flatten.sort).to eq(weighted_files.sort)
  end

  it "rejects duplicate, omitted, and empty workers" do
    expect(described_class.split(["spec/one_spec.rb"], {})).to eq([["spec/one_spec.rb"]])
    expect { described_class.split([files.first, files.first], costs) }.to raise_error(ArgumentError)
    expect { described_class.validate!(files, [[files.first], []]) }.to raise_error(ArgumentError, /duplicate, omitted, or empty/)
    expect { described_class.validate!(files, [files, files]) }.to raise_error(ArgumentError, /duplicate, omitted, or empty/)
  end

  it "supports one, two, and three workers and reports invalid overrides" do
    [1, 2, 3].each do |worker_count|
      partitions = described_class.split(files, costs, worker_count: worker_count)

      expect(partitions.size).to eq(worker_count)
      expect(partitions.flatten.sort).to eq(files.sort)
    end
    expect(described_class.split([files.first], costs, worker_count: 3).size).to eq(1)
    expect { ActiveImpactParallelRSpec.worker_count("4") }.to raise_error(ArgumentError, /must be 1, 2, or 3/)
    expect { ActiveImpactParallelRSpec.worker_count("invalid") }.to raise_error(ArgumentError, /must be 1, 2, or 3/)
  end
end

RSpec.describe ActiveImpactParallelRSpec::Runner do
  it "runs every discovered file in isolated workers and combines example IDs" do
    with_fixture(mode: "pass") do |root, log_path|
      output, error = StringIO.new, StringIO.new
      status = described_class.new(root: root, workers: 3, output: output, error: error).run
      workers = worker_logs(log_path)

      expect(status).to eq(0), error.string
      expect(workers.size).to eq(3), "#{output.string}\n#{error.string}"
      expect(output.string).to include("4 examples, 0 failures, 0 pending across 3 workers", "Worker 1 starting", "Worker 1 finished")
      expect(workers.map { |worker| worker.fetch("cwd") }.uniq).to eq([File.realpath(root)])
      expect(workers.map { |worker| worker.fetch("home") }.uniq.size).to eq(3)
      expect(workers.map { |worker| worker.fetch("tmpdir") }.uniq.size).to eq(3)
      expect(workers.map { |worker| worker.fetch("status_path") }.uniq.size).to eq(3)
      expect(workers.map { |worker| worker.fetch("report") }.uniq.size).to eq(3)
      expect(workers.flat_map { |worker| worker.fetch("files") }.sort).to eq(%w[spec/alpha_spec.rb spec/beta_spec.rb spec/failure_spec.rb spec/new_spec.rb])
      expect(git_worktree_count(root)).to eq(1)
    end
  end

  it "runs every discovered file in one worker when requested" do
    with_fixture(mode: "pass") do |root, log_path|
      output, error = StringIO.new, StringIO.new
      status = described_class.new(root: root, workers: 1, output: output, error: error).run

      expect(status).to eq(0), error.string
      expect(worker_logs(log_path).size).to eq(1)
      expect(output.string).to include("4 examples, 0 failures, 0 pending across 1 workers")
    end
  end

  it "does not pass the worker override or seed to RSpec subprocesses" do
    with_fixture(mode: "pass") do |root, log_path|
      previous_workers, previous_seed = ENV.values_at("ACTIVEIMPACT_RSPEC_WORKERS", "ACTIVEIMPACT_RSPEC_SEED")
      ENV["ACTIVEIMPACT_RSPEC_WORKERS"] = "3"
      ENV["ACTIVEIMPACT_RSPEC_SEED"] = "20261214"
      output, error = StringIO.new, StringIO.new

      expect(described_class.new(root: root, workers: 2, output: output, error: error).run).to eq(0), error.string
      workers = worker_logs(log_path)
      expect(workers.map { |worker| worker["worker_override"] }).to all(be_nil)
      expect(workers.map { |worker| worker["seed_override"] }).to all(be_nil)
    ensure
      previous_workers ? ENV["ACTIVEIMPACT_RSPEC_WORKERS"] = previous_workers : ENV.delete("ACTIVEIMPACT_RSPEC_WORKERS")
      previous_seed ? ENV["ACTIVEIMPACT_RSPEC_SEED"] = previous_seed : ENV.delete("ACTIVEIMPACT_RSPEC_SEED")
    end
  end

  it "reports worker command failures without changing Git worktrees" do
    with_fixture(mode: "fail") do |root, _log_path|
      File.write(File.join(root, "spec/failure_spec.rb"), "RSpec.describe(1) { it { expect(false).to eq(true) } }\n")
      output, error = StringIO.new, StringIO.new
      status = described_class.new(root: root, output: output, error: error).run

      expect(status).to eq(1)
      expect(error.string).to include("Worker", "fixture failure", "spec/failure_spec.rb")
      expect(git_worktree_count(root)).to eq(1)
    end
  end

  it "tests the working file content when staged and unstaged versions differ" do
    with_fixture(mode: "pass") do |root, _log_path|
      path = File.join(root, "spec/alpha_spec.rb")
      File.write(path, "RSpec.describe(1) { it { expect(true).to eq(true) } }\n")
      git_at(root, "add", "spec/alpha_spec.rb")
      staged = git_at(root, "diff", "--cached", "--binary")
      File.write(path, "RSpec.describe(1) { it { expect(false).to eq(true) } }\n")
      status_before = git_at(root, "status", "--porcelain", "--untracked-files=all")
      worktree_count_before = git_worktree_count(root)
      output, error = StringIO.new, StringIO.new

      result = described_class.new(root: root, workers: 2, output: output, error: error).run

      expect(result).to eq(1)
      expect(error.string).to include("spec/alpha_spec.rb[1:1]")
      expect(git_at(root, "diff", "--cached", "--binary")).to eq(staged)
      expect(git_at(root, "status", "--porcelain", "--untracked-files=all")).to eq(status_before)
      expect(git_worktree_count(root)).to eq(worktree_count_before)
    end
  end

  it "discovers untracked specs and respects deletions and renames with spaces" do
    with_fixture(mode: "pass") do |root, log_path|
      File.delete(File.join(root, "spec/beta_spec.rb"))
      File.rename(File.join(root, "spec/alpha_spec.rb"), File.join(root, "spec/a space_spec.rb"))
      File.write(File.join(root, "spec/untracked_spec.rb"), "RSpec.describe(1) { it { expect(false).to eq(true) } }\n")
      output, error = StringIO.new, StringIO.new

      result = described_class.new(root: root, workers: 3, output: output, error: error).run
      files = worker_logs(log_path).flat_map { |worker| worker.fetch("files") }

      expect(result).to eq(1)
      expect(files).to include("spec/a space_spec.rb", "spec/untracked_spec.rb")
      expect(files).not_to include("spec/alpha_spec.rb", "spec/beta_spec.rb")
      expect(error.string).to include("spec/untracked_spec.rb[1:1]")
      expect(git_worktree_count(root)).to eq(1)
    end
  end

  it "rejects missing, malformed, duplicated, and omitted worker reports" do
    {"missing" => "Could not read worker report", "malformed" => "Could not read worker report",
     "invalid_summary" => "invalid or incomplete",
     "invalid_examples" => "invalid or incomplete",
     "duplicate" => "invalid or incomplete", "omit" => "omitted or added example IDs",
     "pending_mismatch" => "invalid or incomplete"}.each do |mode, message|
      with_fixture(mode: mode) do |root, _log_path|
        output, error = StringIO.new, StringIO.new
        result = described_class.new(root: root, workers: 2, output: output, error: error).run

        expect(result).to eq(1), mode
        expect(error.string).to include(message), mode
      end
    end
  end

  it "rejects an empty project and filtered invocations" do
    with_fixture(mode: "pass") do |root, _log_path|
      FileUtils.rm_rf(File.join(root, "spec"))
      output, error = StringIO.new, StringIO.new

      expect(described_class.new(root: root, output: output, error: error).run).to eq(1)
      expect(error.string).to include("nonempty")
    end
    with_fixture(mode: "pass") do |root, _log_path|
      previous = ENV["SPEC_OPTS"]
      ENV["SPEC_OPTS"] = "--tag focus"
      output, error = StringIO.new, StringIO.new

      expect(described_class.new(root: root, output: output, error: error).run).to eq(1)
      expect(error.string).to include("focused runs")
    ensure
      previous ? ENV["SPEC_OPTS"] = previous : ENV.delete("SPEC_OPTS")
    end
  end

  it "fails if project inputs change while workers are still running" do
    with_fixture(mode: "changing") do |root, log_path|
      previous_duration = ENV["ACTIVEIMPACT_PARALLEL_TEST_SLEEP"]
      ENV["ACTIVEIMPACT_PARALLEL_TEST_SLEEP"] = "0.3"
      output, error = StringIO.new, StringIO.new
      runner = Thread.new { described_class.new(root: root, output: output, error: error).run }
      wait_for_workers(log_path, File.join(File.dirname(log_path), "runner-error.log"))
      File.write(File.join(root, "spec/alpha_spec.rb"), "RSpec.describe(1) { it { expect(true).to eq(true) } } # moved mid-run\n")

      expect(runner.value).to eq(1)
      expect(error.string).to include("inputs changed during execution", "does not qualify the current worktree")
    ensure
      previous_duration ? ENV["ACTIVEIMPACT_PARALLEL_TEST_SLEEP"] = previous_duration : ENV.delete("ACTIVEIMPACT_PARALLEL_TEST_SLEEP")
    end
  end

  it "reports worker crashes without changing Git worktrees" do
    with_fixture(mode: "crash") do |root, _log_path|
      output, error = StringIO.new, StringIO.new
      status = described_class.new(root: root, output: output, error: error).run

      expect(status).to eq(1)
      expect(error.string).to include("Worker", "signal 9")
      expect(git_worktree_count(root)).to eq(1)
    end
  end

  it "terminates and reaps interrupted workers without changing Git worktrees" do
    with_fixture(mode: "sleep") do |root, log_path|
      status = interrupted_runner(root, log_path)
      worker_pids = worker_logs(log_path).map { |worker| worker.fetch("pid") }

      expect(status.exitstatus).to eq(130)
      expect(worker_pids).to all(satisfy { |pid| process_gone?(pid) })
      expect(git_worktree_count(root)).to eq(1)
    end
  end

  def with_fixture(mode:)
    Dir.mktmpdir("activeimpact-parallel-fixture-") do |root|
      Dir.mktmpdir("activeimpact-parallel-logs-") do |logs|
        log_path = setup_fixture(root, logs)
        with_fixture_environment(root, mode, log_path) { yield root, log_path }
      end
    end
  end

  def setup_fixture(root, logs)
    write_fixture(root, "spec/alpha_spec.rb")
    write_fixture(root, "spec/beta_spec.rb")
    write_fixture(root, "spec/failure_spec.rb")
    write_fixture(root, "spec/new_spec.rb")
    write_timing_fixture(root)
    write_bundle_fixture(root)
    git_fixture(root)
    File.join(logs, "worker-log")
  end

  def write_fixture(root, path)
    file = File.join(root, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, "RSpec.describe(#{path.dump}) { it { expect(true).to eq(true) } }\n")
  end

  def write_timing_fixture(root)
    path = File.join(root, "spec/support/rspec_timings.json")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate("spec/alpha_spec.rb" => 2.0, "spec/beta_spec.rb" => 1.0))
  end

  def write_bundle_fixture(root)
    ruby = File.join(root, "fake_bundle.rb")
    File.write(ruby, fake_bundle_source)
    path = File.join(root, "fake-bin/bundle")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "#!/bin/sh\nexec #{[RbConfig.ruby, ruby].shelljoin} \"$@\"\n")
    File.chmod(0o700, path)
  end

  def fake_bundle_source
    <<~RUBY
      # frozen_string_literal: true
      require "json"
      arguments = ARGV
      report = arguments.fetch(arguments.index("--out") + 1)
      files = arguments.grep(/\\Aspec\\/.*_spec\\.rb\\z/)
      discovery = arguments.include?("--dry-run")
      examples = files.map do |file|
        failed = !discovery && File.read(file).include?("expect(false)")
        {"id" => "./\#{file}[1:1]", "file_path" => "./\#{file}", "status" => failed ? "failed" : "passed",
         "exception" => failed ? {"class" => "FakeError", "message" => "fixture failure"} : nil}
      end
      unless discovery
        log = "\#{ENV.fetch("ACTIVEIMPACT_PARALLEL_TEST_LOG")}-\#{Process.pid}.json"
        File.write(log, JSON.generate("cwd" => Dir.pwd, "home" => ENV.fetch("HOME"),
          "tmpdir" => ENV.fetch("TMPDIR"), "status_path" => ENV.fetch("ACTIVEIMPACT_RSPEC_STATUS_PATH"),
          "report" => report, "worker_override" => ENV["ACTIVEIMPACT_RSPEC_WORKERS"],
          "seed_override" => ENV["ACTIVEIMPACT_RSPEC_SEED"], "files" => files, "pid" => Process.pid))
        puts "Worker \#{ENV.fetch("ACTIVEIMPACT_RSPEC_WORKER_ID")}: \#{examples.size}/\#{examples.size} examples complete."
      end
      failures = examples.count { |example| example["status"] == "failed" }
      pending = examples.count { |example| example["status"] == "pending" }
      pending += 1 if ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "pending_mismatch" && !discovery
      File.write(report, JSON.generate("summary" => {"example_count" => examples.size, "failure_count" => failures,
        "pending_count" => pending}, "examples" => examples))
      if failures.positive? && !discovery
        warn "fixture failure"
        exit 9
      end
      Process.kill("KILL", Process.pid) if ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "crash" && files.include?("spec/failure_spec.rb") && !discovery
      if ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "missing" && !discovery
        File.delete(report) if File.exist?(report)
      elsif ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "malformed" && !discovery
        File.write(report, "{")
      elsif ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "invalid_summary" && !discovery
        File.write(report, JSON.generate("summary" => nil, "examples" => examples))
      elsif ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "invalid_examples" && !discovery
        File.write(report, JSON.generate("summary" => {"example_count" => 1, "failure_count" => 0,
          "pending_count" => 0}, "examples" => "invalid"))
      elsif ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "duplicate" && !discovery
        examples << examples.first
        File.write(report, JSON.generate("summary" => {"example_count" => examples.size, "failure_count" => 0}, "examples" => examples))
      elsif ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "omit" && !discovery
        examples.pop
        File.write(report, JSON.generate("summary" => {"example_count" => examples.size, "failure_count" => 0}, "examples" => examples))
      end
      if %w[sleep changing].include?(ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"]) && !discovery
        sleep ENV.fetch("ACTIVEIMPACT_PARALLEL_TEST_SLEEP", "30").to_f
      end
    RUBY
  end

  def with_fixture_environment(root, mode, log_path)
    previous = ENV.to_hash
    ENV["PATH"] = "#{root}/fake-bin:#{ENV.fetch("PATH")}"
    ENV.delete("SPEC")
    ENV.delete("SPEC_OPTS")
    ENV.delete("ACTIVEIMPACT_RSPEC_WORKERS")
    ENV.delete("ACTIVEIMPACT_RSPEC_SEED")
    ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] = mode
    ENV["ACTIVEIMPACT_PARALLEL_TEST_LOG"] = log_path
    yield
  ensure
    ENV.replace(previous)
  end

  def git_fixture(root)
    git_at(root, "init", "-b", "main")
    git_at(root, "config", "user.name", "Parallel fixture")
    git_at(root, "config", "user.email", "parallel-fixture@example.test")
    git_at(root, "add", ".")
    git_at(root, "commit", "-m", "Fixture")
  end

  def git_at(root, *args)
    output, error, status = Open3.capture3("git", *args, chdir: root)
    raise error unless status.success?
    output
  end

  def git_worktree_count(root)
    output, = Open3.capture3("git", "worktree", "list", chdir: root)
    output.lines.count
  end

  def worker_logs(prefix)
    Dir.glob("#{prefix}-*.json").sort.map { |path| JSON.parse(File.read(path)) }
  end

  def interrupted_runner(root, log_path)
    pid = nil
    env = {"PATH" => "#{root}/fake-bin:#{ENV.fetch("PATH")}", "ACTIVEIMPACT_PARALLEL_TEST_MODE" => "sleep",
           "ACTIVEIMPACT_PARALLEL_TEST_LOG" => log_path}
    Dir.mktmpdir("activeimpact-parallel-output-") do |logs|
      pid = Process.spawn(env, RbConfig.ruby, script_path, chdir: root,
        out: File.join(logs, "stdout"), err: File.join(logs, "stderr"), pgroup: true)
      wait_for_workers(log_path, File.join(logs, "stderr"))
      Process.kill("INT", pid)
      Process.wait2(pid).last
    end
  rescue Errno::ECHILD, Errno::ESRCH
    nil
  ensure
    terminate_test_runner(pid) if pid
  end

  def terminate_test_runner(pid)
    Process.kill("TERM", pid)
    Process.waitpid(pid)
  rescue Errno::ECHILD, Errno::ESRCH
    nil
  end

  def wait_for_workers(path, error_path)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    sleep 0.02 until Dir.glob("#{path}-*.json").size == 3 || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    raise "Parallel RSpec workers did not start: #{File.read(error_path)}" unless Dir.glob("#{path}-*.json").size == 3
  end

  def process_gone?(pid)
    Process.kill(0, pid)
    false
  rescue Errno::ESRCH
    true
  end

  def script_path
    File.expand_path("../../bin/agent/parallel_rspec.rb", __dir__)
  end
end
