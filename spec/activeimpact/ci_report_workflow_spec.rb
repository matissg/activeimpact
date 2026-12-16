# frozen_string_literal: true

require "json"
require "yaml"
require_relative "../support/repository"

RSpec.describe "Packaged CI evidence workflow" do
  include_context "a Git project"

  let(:examples) { File.expand_path("../../examples/github-actions", __dir__) }
  let(:workflow) { YAML.safe_load_file(File.join(examples, "activeimpact-ci-report.yml")) }
  let(:steps) { workflow.fetch("jobs").fetch("full-suite").fetch("steps") }
  let(:capture) { steps.find { |step| step["name"]&.start_with?("Capture") } }
  let(:suite) { steps.find { |step| step["id"] == "specs" } }
  let(:producer) { steps.find { |step| step["name"]&.start_with?("Build") } }

  around do |example|
    Dir.mktmpdir do |runner|
      @runner = runner
      @checkout = File.join(runner, "checkout")
      example.run
    end
  end

  def checkout(failing: false, depth: steps.first.dig("with", "fetch-depth") || 1)
    script = "build-activeimpact-ci-report.rb"
    write("examples/github-actions/#{script}", File.read(File.join(examples, script)))
    @base = commit
    write("spec/example_spec.rb", "RSpec.describe('example') { it { expect(true).to eq(#{!failing}) } }")
    commit
    options = depth.zero? ? [] : ["--depth", depth.to_s]
    git("clone", "--quiet", "--no-local", *options, @root, @checkout)
    git("-C", @checkout, "remote", "set-url", "origin", "https://github.com/example/sample.git")
  end

  def run_step(step, env = {})
    values = {"BASE_SHA" => @base, "RUNNER_TEMP" => @runner, "GITHUB_RUN_ID" => "123",
              "GITHUB_RUN_ATTEMPT" => "1", "GITHUB_ENV" => File.join(@runner, "env"),
              "ACTIVEIMPACT_SIMPLECOV_VERSION" => nil, "SPEC_OPTS" => nil, "RSPEC_OPTS" => nil}
    Open3.capture3(values.merge(env), "bash", "-e", "-c", step.fetch("run"), chdir: @checkout)
  end

  it "requires the base and fails provenance capture on a shallow checkout" do
    checkout(depth: 1)
    expect(run_step(capture).last).not_to be_success
    expect(File.size(File.join(@runner, "provenance.json"))).to eq(0)
  end

  [true, false].each do |failing|
    it "retains the #{failing ? "failed" : "passed"} suite outcome and builds an inspectable report" do
      checkout(failing: failing)
      output, error, status = run_step(capture)
      expect(status).to be_success, output + error
      output, error, status = run_step(suite)
      expect(status.exitstatus).to eq(failing ? 1 : 0), output + error
      conclusion = status.success? ? "success" : "failure"
      output, error, built = run_step(producer, {"ACTIVEIMPACT_PROVIDER_CONCLUSION" => conclusion,
        "ACTIVEIMPACT_TEST_CONCLUSION" => conclusion})
      expect(built).to be_success, output + error
      manifest = File.join(@runner, "activeimpact-report/activeimpact-ci-report.json")
      raw, error, result = Open3.capture3("bundle", "exec", "activeimpact", "evidence", "--base", @base,
        "--ci-report", manifest, "--json", chdir: @checkout)
      expect(result.exitstatus).to eq(2), error
      report = JSON.parse(raw).dig("evidence", "ci_report")
      expect(report).to include("matched" => true, "passed" => !failing, "authenticated" => false)
      expect(report.fetch("tests")).to include("examples" => 1, "failures" => (failing ? 1 : 0))
      expect(suite.fetch("run")).not_to include("RUBYOPT")
      expect(suite["continue-on-error"]).to be_falsey
      expect(producer["if"]).to eq("always()")
      expect(producer.fetch("env").values_at("ACTIVEIMPACT_PROVIDER_CONCLUSION", "ACTIVEIMPACT_TEST_CONCLUSION"))
        .to eq(["${{ steps.specs.outcome }}"] * 2)
      expect(workflow.dig("jobs", "full-suite", "continue-on-error")).to be_falsey
      expect(steps.last).to include("if" => "always()", "uses" => start_with("actions/upload-artifact@"))
      expect(steps.first.fetch("with")).to include("persist-credentials" => false, "fetch-depth" => 0)
      expect(workflow["permissions"]).to eq("contents" => "read")
    end
  end
end
