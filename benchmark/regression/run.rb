# frozen_string_literal: true

require "json"
require "fileutils"
require "tmpdir"
require_relative "scenario_runner"
require_relative "report"

module ActiveImpactRegression
  class Run
    SEED = 20_261_213
    private_constant :SEED

    def initialize(repository_root: File.expand_path("../..", __dir__))
      @repository_root = repository_root
      @cases = JSON.parse(File.read(File.join(__dir__, "../fixtures/cases.json")))
      @suite_manifests = JSON.parse(File.read(File.join(__dir__, "../fixtures/suite_manifests.json")))
    end

    def call
      Dir.mktmpdir("activeimpact-o4.1-") do |workspace|
        runner = ScenarioRunner.new(repository_root: @repository_root, workspace: workspace,
          suite_manifests: @suite_manifests)
        results = run_cases(runner)
        report = Report.new(results, SEED).to_h
        puts JSON.pretty_generate(report)
        if report.dig(:promotion_gate, :status) == "blocked"
          1
        else
          0
        end
      end
    rescue => error
      warn "O4.1 corpus failed: #{error.message}"
      1
    end

    private

    def run_cases(runner)
      @cases.shuffle(random: Random.new(SEED)).flat_map do |scenario|
        result = runner.run(scenario)
        calibrations = scenario.fetch("calibrations", []).map do |name|
          runner.run(scenario, calibration: name)
        end
        [result, *calibrations]
      end
    end
  end
end
