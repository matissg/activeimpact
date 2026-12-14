# frozen_string_literal: true

require "json"
require "open3"

module ActiveImpactBenchmark
  class ChildProcess
    PYTHON_PROBE = <<~PYTHON
      import json, subprocess, sys, time
      try:
        import resource
      except ImportError:
        resource = None
      command = sys.argv[1:]
      request = sys.stdin.buffer.read()
      started = time.perf_counter()
      result = subprocess.run(command, input=request, capture_output=True)
      elapsed = time.perf_counter() - started
      rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss if resource else None
      scale = 1 if sys.platform == "darwin" else 1024 if sys.platform.startswith("linux") else None
      print(json.dumps({
        "exit_code": result.returncode,
        "stdout": result.stdout.decode("utf-8", errors="replace"),
        "stderr": result.stderr.decode("utf-8", errors="replace"),
        "process_seconds": elapsed,
        "peak_rss_bytes": int(rss * scale) if rss is not None and scale else None
      }))
    PYTHON
    private_constant :PYTHON_PROBE

    def self.run(command, request)
      new(command, request).run
    end

    def initialize(command, request)
      @command, @request = command, request
    end

    def run
      output, = Open3.capture3("python3", "-c", PYTHON_PROBE, *@command, stdin_data: @request)
      decode(JSON.parse(output))
    rescue Errno::ENOENT
      fallback
    end

    private

    def decode(data)
      {exit_code: data.fetch("exit_code"), stdout: data.fetch("stdout"),
       stderr: data.fetch("stderr"), process_seconds: data.fetch("process_seconds"),
       peak_rss_bytes: data.fetch("peak_rss_bytes")}
    end

    def fallback
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      stdout, stderr, status = Open3.capture3(*@command, stdin_data: @request)
      {exit_code: status.exitstatus, stdout: stdout, stderr: stderr,
       process_seconds: Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, peak_rss_bytes: nil}
    end
  end
end
