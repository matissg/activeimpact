# frozen_string_literal: true

require "json"
require_relative "instrumentation"
require_relative "operation"

module ActiveImpactBenchmark
  class Worker
    def self.run
      new(JSON.parse($stdin.read)).run
    rescue ArgumentError, JSON::ParserError, SystemCallError => error
      warn error.message
      exit 1
    end

    def initialize(request)
      @request = request
      @source = File.expand_path(request.fetch("source"))
      $LOAD_PATH.unshift(File.join(@source, "lib"))
    end

    def run
      booted = monotonic
      Instrumentation.install
      require "activeimpact"
      verify_source!
      @operation = Operation.new(@request)
      boot_seconds = monotonic - booted
      warmup_calls = @request.fetch("warmup").times { measure }
      samples = @request.fetch("repetitions").times.map { measure }
      puts JSON.generate(version: ActiveImpact::VERSION, boot_seconds: boot_seconds,
        warmup_calls: warmup_calls, samples: samples)
    end

    private

    def measure
      GC.start
      Instrumentation.reset
      started = monotonic
      status, stdout, stderr, facts = @operation.perform
      seconds = monotonic - started
      @operation.validate(status, facts)
      {seconds: seconds, exit_code: status, output_bytes: stdout.bytesize, stderr_bytes: stderr.bytesize,
       parse_count: Instrumentation.parses, git_open3_calls: Instrumentation.git_open3_calls,
       git_system_calls: Instrumentation.git_system_calls, facts: facts,
       signature: @operation.signature(status, stdout, stderr, facts)}
    end

    def verify_source!
      expected = File.expand_path("lib/activeimpact.rb", @source)
      loaded = $LOADED_FEATURES.any? { |feature| File.expand_path(feature) == expected }
      raise ArgumentError, "Worker loaded ActiveImpact outside requested source" unless loaded
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
