# frozen_string_literal: true

require "json"
require "bundler"
require "digest"
require "etc"
require "optparse"
require "rbconfig"
require_relative "performance/child_process"
require_relative "performance/fixture_digest"
require_relative "performance/metric_summary"
require_relative "performance/source_digest"

module ActiveImpactBenchmark
  class Performance
    def initialize(arguments)
      @arguments = arguments
    end

    def run
      options = parse
      rows = profiles(options)
      puts JSON.pretty_generate(report(options, rows))
    rescue ArgumentError, JSON::ParserError, SystemCallError => error
      warn error.message
      1
    end

    private

    def parse
      options = {fixtures: {}, repetitions: 20, warmup: 2}
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: ruby benchmark/performance.rb --candidate PATH [--reference PATH] --fixture NAME=ROOT ..."
        opts.on("--candidate PATH", "Candidate gem source root") { |path| options[:candidate] = path }
        opts.on("--reference PATH", "Original gem source root; profiles audit, snapshot and impact") { |path| options[:reference] = path }
        opts.on("--fixture NAME=ROOT", "Git fixture root; repeat for small, large, nested") { |value| add_fixture(options, value) }
        opts.on("--repetitions N", Integer, "Measured cold processes and warm calls (20)") { |value| options[:repetitions] = value }
        opts.on("--warmup N", Integer, "Unmeasured calls before warm samples (2)") { |value| options[:warmup] = value }
      end
      parser.parse!(@arguments)
      raise ArgumentError, parser.to_s unless @arguments.empty?
      validate(options)
      options
    end

    def add_fixture(options, value)
      name, path = value.split("=", 2)
      raise ArgumentError, "Fixture must use NAME=ROOT" unless name && path
      options[:fixtures][name] = File.expand_path(path)
    end

    def validate(options)
      raise ArgumentError, "--candidate must point to a gem source root" unless File.file?(File.join(options[:candidate].to_s, "lib/activeimpact.rb"))
      raise ArgumentError, "--reference must point to a gem source root" if options[:reference] && !File.file?(File.join(options[:reference], "lib/activeimpact.rb"))
      raise ArgumentError, "Provide small, large and nested fixtures" unless %w[small large nested].all? { |name| options[:fixtures].key?(name) }
      raise ArgumentError, "Repetitions must be at least two and warmup must be nonnegative" unless options[:repetitions] >= 2 && options[:warmup] >= 0
      options[:fixtures].each_value { |path| raise ArgumentError, "Fixture is not a directory: #{path}" unless File.directory?(path) }
      options[:candidate] = File.expand_path(options[:candidate])
      options[:reference] = File.expand_path(options[:reference]) if options[:reference]
    end

    def profiles(options)
      rows = []
      options[:fixtures].sort.each do |fixture, root|
        %w[audit snapshot impact review session_start].each do |operation|
          rows << profile("candidate", options[:candidate], fixture, root, operation, options)
        end
        if options[:reference]
          %w[audit snapshot impact].each do |operation|
            rows << profile("reference", options[:reference], fixture, root, operation, options)
          end
        end
      end
      rows
    end

    def profile(source_name, source, fixture, root, operation, options)
      source_before = SourceDigest.call(source)
      before = FixtureDigest.call(root)
      cold = cold_samples(source, root, operation, options[:repetitions])
      warm = invoke(source, root, operation, warmup: options[:warmup], repetitions: options[:repetitions])
      samples = cold + warm.fetch("samples")
      signatures = samples.map { |sample| sample.fetch("signature") }.uniq
      raise ArgumentError, "#{source_name}/#{fixture}/#{operation} produced inconsistent results" unless signatures.one?
      after = FixtureDigest.call(root)
      raise ArgumentError, "Fixture changed during #{fixture}/#{operation}" unless before == after
      raise ArgumentError, "Analyzer source changed during #{fixture}/#{operation}" unless source_before == SourceDigest.call(source)
      row(source_name, fixture, operation, warm, cold, before, source_before)
    end

    def row(source, fixture, operation, warm, cold, fixture_state, source_digest)
      samples = cold + warm.fetch("samples")
      {source: source, version: warm.fetch("version"), fixture: fixture, operation: operation,
       fixture_revision: fixture_state[:revision], fixture_digest: fixture_state[:digest],
       source_digest: source_digest,
       signature: samples.first.fetch("signature"), facts: samples.first.fetch("facts"),
       cold_analysis: MetricSummary.summarize(cold),
       cold_process_seconds: MetricSummary.statistics(cold.map { |sample| sample.fetch("process_seconds") }),
       cold_startup_seconds: MetricSummary.statistics(cold.map { |sample| sample.fetch("process_seconds") - sample.fetch("seconds") }),
       worker_boot_seconds: MetricSummary.statistics(cold.map { |sample| sample.fetch("boot_seconds") }),
       warm_analysis: MetricSummary.summarize(warm.fetch("samples")),
       peak_rss_bytes: (cold + [warm]).filter_map { |sample| sample["peak_rss_bytes"] }.max,
       warmup_calls: warm.fetch("warmup_calls"), warm_process_seconds: warm.fetch("process_seconds"),
       warm_boot_seconds: warm.fetch("boot_seconds")}
    end

    def cold_samples(source, root, operation, repetitions)
      repetitions.times.map do
        worker = invoke(source, root, operation, warmup: 0, repetitions: 1)
        worker.fetch("samples").first.merge("process_seconds" => worker.fetch("process_seconds"),
          "boot_seconds" => worker.fetch("boot_seconds"), "peak_rss_bytes" => worker.fetch("peak_rss_bytes"))
      end
    end

    def invoke(source, root, operation, warmup:, repetitions:)
      request = JSON.generate(source: source, root: root, operation: operation, warmup: warmup, repetitions: repetitions)
      command = [RbConfig.ruby, File.expand_path(__FILE__), "--worker"]
      result = ChildProcess.run(command, request)
      raise ArgumentError, "Benchmark worker failed: #{result[:stderr]}" unless result[:exit_code].zero?
      worker = JSON.parse(result[:stdout])
      worker.merge("process_seconds" => result[:process_seconds], "peak_rss_bytes" => result[:peak_rss_bytes])
    end

    def report(options, rows)
      comparisons = rows.select { |row| %w[audit snapshot impact].include?(row[:operation]) }
        .group_by { |row| row[:fixture] }.transform_values do |fixture_rows|
        fixture_rows.group_by { |row| row[:operation] }.transform_values do |group|
          candidate, reference = group.partition { |row| row[:source] == "candidate" }.map(&:first)
          {comparable: !reference.nil?, semantic_match: reference && candidate[:signature] == reference[:signature]}
        end
      end
      lock = File.binread("#{ENV.fetch("BUNDLE_GEMFILE", "Gemfile")}.lock")
      {schema_version: 1, ruby: RUBY_VERSION, platform: RUBY_PLATFORM, processors: Etc.nprocessors,
       host: Etc.uname.slice(:sysname, :release, :machine), bundler: Bundler::VERSION,
       bundle_lock_sha256: Digest::SHA256.hexdigest(lock),
       repetitions: options[:repetitions], warmup: options[:warmup], percentile_method: "nearest rank",
       memory_metric: "child ru_maxrss high-water mark",
       semantic_comparisons: comparisons, results: rows}
    end
  end
end

if ARGV.first == "--worker"
  require_relative "performance/worker"
  ActiveImpactBenchmark::Worker.run
else
  exit(ActiveImpactBenchmark::Performance.new(ARGV).run || 0)
end
