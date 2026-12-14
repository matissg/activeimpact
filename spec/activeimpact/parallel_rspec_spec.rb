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
    partitions = described_class.split(weighted_files, weighted_costs)

    expect(partitions).to eq([%w[spec/slow_spec.rb spec/unmeasured_spec.rb spec/new_spec.rb], %w[spec/quick_spec.rb spec/last_spec.rb]])
    expect(partitions.flatten.sort).to eq(weighted_files.sort)
  end

  it "rejects duplicate, omitted, and empty workers" do
    expect { described_class.split(["spec/one_spec.rb"], {}) }.to raise_error(ArgumentError)
    expect { described_class.split([files.first, files.first], costs) }.to raise_error(ArgumentError)
    expect { described_class.validate!(files, [[files.first], []]) }.to raise_error(ArgumentError, /duplicate, omitted, or empty/)
    expect { described_class.validate!(files, [files, files]) }.to raise_error(ArgumentError, /duplicate, omitted, or empty/)
  end
end

RSpec.describe ActiveImpactParallelRSpec::Runner do
  it "runs every discovered file in isolated workers and combines example IDs" do
    with_fixture(mode: "pass") do |root, log_path|
      output, error = StringIO.new, StringIO.new
      status = described_class.new(root: root, output: output, error: error).run
      workers = worker_logs(log_path)

      expect(status).to eq(0), error.string
      expect(workers.size).to eq(2), "#{output.string}\n#{error.string}"
      expect(output.string).to include("4 examples, 0 failures")
      expect(workers.map { |worker| worker.fetch("cwd") }.uniq.size).to eq(2)
      expect(workers.map { |worker| worker.fetch("home") }.uniq.size).to eq(2)
      expect(workers.map { |worker| worker.fetch("tmpdir") }.uniq.size).to eq(2)
      expect(worktrees(root)).to eq(1)
    end
  end

  it "reports worker command failures and cleans its worktrees" do
    with_fixture(mode: "fail") do |root, _log_path|
      output, error = StringIO.new, StringIO.new
      status = described_class.new(root: root, output: output, error: error).run

      expect(status).to eq(1)
      expect(error.string).to include("Worker", "fixture failure", "spec/failure_spec.rb")
      expect(worktrees(root)).to eq(1)
    end
  end

  it "reports worker crashes and cleans its worktrees" do
    with_fixture(mode: "crash") do |root, _log_path|
      output, error = StringIO.new, StringIO.new
      status = described_class.new(root: root, output: output, error: error).run

      expect(status).to eq(1)
      expect(error.string).to include("Worker", "signal 9")
      expect(worktrees(root)).to eq(1)
    end
  end

  it "terminates and reaps workers when interrupted" do
    with_fixture(mode: "sleep") do |root, log_path|
      status = interrupted_runner(root, log_path)
      worker_pids = worker_logs(log_path).map { |worker| worker.fetch("pid") }

      expect(status.exitstatus).to eq(130)
      expect(worker_pids).to all(satisfy { |pid| process_gone?(pid) })
      expect(worktrees(root)).to eq(1)
    end
  end

  def with_fixture(mode:)
    Dir.mktmpdir("activeimpact-parallel-fixture-") do |root|
      log_path = setup_fixture(root)
      with_fixture_environment(root, mode, log_path) { yield root, log_path }
    end
  end

  def setup_fixture(root)
    write_fixture(root, "spec/alpha_spec.rb")
    write_fixture(root, "spec/beta_spec.rb")
    write_fixture(root, "spec/failure_spec.rb")
    write_fixture(root, "spec/new_spec.rb")
    write_timing_fixture(root)
    write_bundle_fixture(root)
    git_fixture(root)
    File.join(root, "worker-log")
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
      failing = ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "fail" && files.include?("spec/failure_spec.rb")
      examples = files.map do |file|
        failed = failing && file == "spec/failure_spec.rb"
        {"id" => "./\#{file}[1:1]", "file_path" => "./\#{file}", "status" => failed ? "failed" : "passed",
         "exception" => failed ? {"class" => "FakeError", "message" => "fixture failure"} : nil}
      end
      log = "\#{ENV.fetch("ACTIVEIMPACT_PARALLEL_TEST_LOG")}-\#{Process.pid}.json"
      File.write(log, JSON.generate("cwd" => Dir.pwd, "home" => ENV.fetch("HOME"),
        "tmpdir" => ENV.fetch("TMPDIR"), "pid" => Process.pid))
      failures = examples.count { |example| example["status"] == "failed" }
      File.write(report, JSON.generate("summary" => {"example_count" => examples.size, "failure_count" => failures}, "examples" => examples))
      if ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "fail" && files.include?("spec/failure_spec.rb")
        warn "fixture failure"
        exit 9
      end
      Process.kill("KILL", Process.pid) if ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "crash" && files.include?("spec/failure_spec.rb")
      sleep 30 if ENV["ACTIVEIMPACT_PARALLEL_TEST_MODE"] == "sleep"
    RUBY
  end

  def with_fixture_environment(root, mode, log_path)
    previous = ENV.to_hash
    ENV["PATH"] = "#{root}/fake-bin:#{ENV.fetch("PATH")}"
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
    _output, error, status = Open3.capture3("git", *args, chdir: root)
    raise error unless status.success?
  end

  def worktrees(root)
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
    sleep 0.02 until Dir.glob("#{path}-*.json").size == 2 || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    raise "Parallel RSpec workers did not start: #{File.read(error_path)}" unless Dir.glob("#{path}-*.json").size == 2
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
