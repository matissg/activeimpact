# frozen_string_literal: true

require "open3"
require "rbconfig"
require "pathname"
require_relative "scenario_workspace"

module ActiveImpactRegression
  class ScenarioRunner
    def initialize(repository_root:, workspace:)
      @repository_root = repository_root
      @workspace = workspace
      @sequence = 0
    end

    def run(scenario, calibration: nil)
      @sequence += 1
      workspace = ScenarioWorkspace.new(repository_root: @repository_root, workspace: @workspace, sequence: @sequence)
      selected_root, full_root = workspace.prepare(scenario)
      plan = load_plan(selected_root)
      selected = selected_run(selected_root, plan, scenario, !calibration.nil?)
      full = run_specs(full_root, nil, "#{@sequence}-full")
      verify_ground_truth!(scenario, plan, full, selected)
      result(scenario, plan, selected, full, calibration)
    end

    private

    def load_plan(root)
      output = command(root, RbConfig.ruby, "-I#{File.join(@repository_root, "lib")}",
        File.join(@repository_root, "exe/activeimpact"), "impact", "--base", "HEAD", "--json")
      JSON.parse(output)
    end

    def selected_run(root, plan, scenario, broken_selection)
      return skipped_result if plan.dig("recommendation", "action") == "manual_review"
      return run_specs(root, nil, "#{@sequence}-selected-escalated") if plan.dig("recommendation", "action") == "full_suite"
      targets = broken_selection ? [] : plan.fetch("targets")
      raise "selected plan has no targets for #{scenario.fetch("name")}" if targets.empty? && !broken_selection
      targets.empty? ? skipped_result : run_specs(root, targets, "#{@sequence}-selected")
    end

    def skipped_result
      {mode: "skipped", failures: [], example_count: 0, errors: []}
    end

    def run_specs(root, targets, label)
      report = File.join(@workspace, "#{label}.json")
      args = [RbConfig.ruby, Gem.bin_path("rspec-core", "rspec"), "--format", "json", "--out", report]
      args.concat(targets) if targets
      output = capture(root, *args)
      parse_spec_report(report, root, output)
    end

    def parse_spec_report(path, root, output)
      data = JSON.parse(File.read(path))
      failures = data.fetch("examples").select { |example| example["status"] == "failed" }.map { |example| failure_id(example, root) }.sort
      {mode: "ran", failures: failures, example_count: data.dig("summary", "example_count"),
       errors: data.dig("summary", "errors_outside_of_examples_count").to_i,
       exit_status: output.fetch(:status)}
    rescue Errno::ENOENT, JSON::ParserError => error
      raise "RSpec did not produce a valid report (#{error.message}): #{output.fetch(:stderr)}"
    end

    def failure_id(example, root)
      path = Pathname.new(example.fetch("file_path"))
      path = path.absolute? ? path.relative_path_from(Pathname.new(root)) : path
      "#{path.cleanpath}|#{example.fetch("full_description")}"
    end

    def verify_ground_truth!(scenario, plan, full, selected)
      expected = scenario.fetch("expected_failures").sort
      raise "full-suite truth mismatch for #{scenario.fetch("name")}: #{full.fetch(:failures)}" unless full.fetch(:failures) == expected
      raise "selected run found failures absent from full run" unless (selected.fetch(:failures) - full.fetch(:failures)).empty?
      action = plan.dig("recommendation", "action")
      raise "plan action mismatch for #{scenario.fetch("name")}: #{action}" unless action == scenario.fetch("expected_action")
      raise "full suite found no examples for #{scenario.fetch("name")}" unless full.fetch(:example_count).positive?
      raise "RSpec reported #{full.fetch(:errors)} errors outside examples" unless full.fetch(:errors).zero?
      verify_exit_status!(full)
      verify_exit_status!(selected) if selected.fetch(:mode) == "ran"
    end

    def verify_exit_status!(execution)
      failed = execution.fetch(:failures).any?
      expected_status = failed ? 1 : 0
      raise "RSpec exit status did not match its failure report" unless execution.fetch(:exit_status) == expected_status
    end

    def result(scenario, plan, selected, full, calibration)
      {scenario: scenario, plan: plan, selected: selected, full: full,
       calibration: calibration}
    end

    def command(root, *args, env: {})
      result = capture(root, *args, env: env)
      raise "#{args.first} failed: #{result.fetch(:stderr)}" unless result.fetch(:status).zero?
      result.fetch(:stdout)
    end

    def capture(root, *args, env: {})
      stdout, stderr, status = Open3.capture3(DETERMINISTIC_ENV.merge(env), *args, chdir: root)
      {stdout: stdout.strip, stderr: stderr.strip, status: status.exitstatus || 1}
    end
  end
end
