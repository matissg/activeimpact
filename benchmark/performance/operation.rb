# frozen_string_literal: true

require "digest"
require "json"
require "securerandom"
require "stringio"
require "tmpdir"

module ActiveImpactBenchmark
  class Operation
    def initialize(request)
      @request = request
      @root = File.expand_path(request.fetch("root"))
    end

    def perform
      case @request.fetch("operation")
      when "benchmark_audit" then benchmark_audit
      when "snapshot" then cli(["snapshot", @root, "--json"])
      when "impact" then cli(["impact", "--base", "HEAD", "--json"])
      when "review" then cli(["review", "--base", "HEAD", "--json"])
      when "session_start" then session_start
      else raise ArgumentError, "Unknown benchmark operation"
      end
    end

    def signature(status, stdout, stderr, facts)
      value = if @request.fetch("operation") == "benchmark_audit"
        Instrumentation.last_report
      else
        JSON.parse(stdout)
      end
      value = value.reject { |key, _| %w[version analyzer_version seconds].include?(key.to_s) } if value.is_a?(Hash)
      Digest::SHA256.hexdigest(JSON.generate([normalize(value), normalize(facts)]))
    rescue JSON::ParserError
      Digest::SHA256.hexdigest(JSON.generate([status, stdout, stderr, facts]))
    end

    def validate(status, facts)
      operation = @request.fetch("operation")
      allowed = (operation == "review") ? [0, 2] : [0]
      raise ArgumentError, "#{operation} exited #{status}" unless allowed.include?(status)
      if operation == "session_start"
        raise ArgumentError, "session_start was incomplete" unless facts[:state_files] == 1
      else
        raise ArgumentError, "#{operation} was incomplete" unless facts[:complete] == true
      end
    end

    private

    def benchmark_audit
      output = StringIO.new
      previous = ARGV.dup
      ARGV.replace([@root])
      capture(output) { load File.expand_path("../audit.rb", __dir__) }
      [0, output.string, "", report_facts(Instrumentation.last_report || {})]
    ensure
      ARGV.replace(previous)
    end

    def cli(arguments)
      if arguments.first == "review"
        require "activeimpact/review"
        Instrumentation.capture_review_targets
      end
      require "activeimpact/cli"
      output, errors = StringIO.new, StringIO.new
      status = capture(output, errors) { Dir.chdir(@root) { ActiveImpact::CLI.new.run(arguments) } }
      [status || 0, output.string, errors.string, output_facts(output.string)]
    end

    def session_start
      require "activeimpact/integration/codex/session_start"
      payload = {hook_event_name: "SessionStart", source: "startup", permission_mode: "default",
                 session_id: SecureRandom.uuid, cwd: @root}
      with_temp_root(payload)
    end

    def with_temp_root(payload)
      Dir.mktmpdir("activeimpact-session-benchmark-") do |temp_root|
        result = run_session(payload, temp_root)
        files = Dir.glob(File.join(temp_root, "**/*.json")).length
        [result[0], result[1], "", {state_files: files}]
      end
    end

    def run_session(payload, temp_root)
      env = ENV.to_h.merge("ACTIVEIMPACT_CODEX_SESSION_HOOKS" => "1", "ACTIVEIMPACT_BASE" => "HEAD")
      output = StringIO.new
      status = Dir.chdir(@root) do
        ActiveImpact::Integration::Codex::SessionStart.new(
          input: StringIO.new(JSON.generate(payload)), output: output, env: env, temp_root: temp_root
        ).run
      end
      [status, output.string]
    end

    def capture(output, errors = StringIO.new)
      old_stdout, old_stderr = $stdout, $stderr
      $stdout, $stderr = output, errors
      yield
    ensure
      $stdout, $stderr = old_stdout, old_stderr
    end

    def report_facts(report)
      {complete: report[:complete], files: report.fetch(:files, []).size,
       warnings: report.fetch(:warnings, []).size, edges: report.fetch(:edges, []).size}
    end

    def output_facts(output)
      value = JSON.parse(output)
      complete = value.key?("complete") ? value["complete"] : value.dig("snapshot", "complete")
      {complete: complete,
       warnings: value["warnings"] || value.dig("snapshot", "warnings"),
       targets: value.dig("plan", "targets") || value["targets"],
       findings: value["findings"] || value.dig("finding_summary", "total"),
       review_targets: Instrumentation.targets}
    rescue JSON::ParserError
      {output_bytes: output.bytesize}
    end

    def normalize(value, path = [])
      case value
      when Hash
        value.filter_map do |key, entry|
          next if path.empty? && %w[version analyzer_version seconds].include?(key.to_s)
          next if path == ["architecture"] && key.to_s == "analyzer_version"
          [key, normalize(entry, path + [key.to_s])]
        end.sort.to_h
      when Array then value.map { |entry| normalize(entry, path) }
      else value
      end
    end
  end
end
