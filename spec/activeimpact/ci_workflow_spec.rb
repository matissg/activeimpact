# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"

RSpec.describe "GitHub Actions pull request workflow" do
  let(:workflow) { File.read(File.expand_path("../../.github/workflows/main.yml", __dir__)) }
  let(:example) { File.read(File.expand_path("../../examples/github-actions/activeimpact-trusted-review.yml", __dir__)) }

  it "keeps the active workflow on the Ruby matrix until the base supports review" do
    jobs = YAML.safe_load(workflow, aliases: true).fetch("jobs")

    expect(jobs.keys).to eq(["build"])
    build = jobs.fetch("build")
    expect(build.dig("strategy", "matrix", "ruby")).to eq(%w[3.4.13 4.0.10])
    expect(build.fetch("env")).to include("ACTIVEIMPACT_RSPEC_WORKERS" => "1")
    expect(workflow).to include("pull_request:", "contents: read", "build:", "matrix:",
      "fetch-depth: 0", "persist-credentials: false",
      "check-size --base", "--trusted-policy", "impact --base", "bundle exec rake",
      "bin/agent/validate_impact_summary.rb")
    expect(workflow).not_to include("activeimpact:", "review --base", "runner.temp")
  end

  it "keeps the trusted review as a consumer example with runner context at step scope" do
    parsed = YAML.safe_load(example, aliases: true)
    jobs = parsed.fetch("jobs")
    job = jobs.fetch("activeimpact")
    steps = job.fetch("steps")
    install = steps.find { |step| step["name"] == "Install trusted dependencies" }
    review = steps.find { |step| step["name"] == "Review pull request and write bounded summary" }

    expect(jobs.keys).to eq(["activeimpact"])
    expect(parsed.fetch("permissions")).to eq("contents" => "read")
    expect(example).to include("path: source", "path: trusted", "github.event.pull_request.base.sha",
      "fetch-depth: 0", "persist-credentials: false", '"$GITHUB_WORKSPACE/trusted/exe/activeimpact"', "--trusted-policy")
    expect(job.fetch("env").values.join).not_to include("runner.")
    expect(install.fetch("env").values.join).to include("runner.temp")
    expect(review.fetch("env").values.join).to include("runner.temp")
    expect(example).not_to match(/pull_request_target|\$\{\{\s*secrets\.|contents:\s*write|issues:\s*write|pull-requests:\s*write/i)
    expect(example).not_to include("render_pull_request_summary.rb", "source/bin/agent/")
  end

  it "replays clean and advisory trusted review results" do
    clean, _error, clean_status = run_review_step(review_report("clean", 0), 0)
    advisory, _error, advisory_status = run_review_step(review_report("review_required", 2), 2)

    expect(clean_status).to be_success
    expect(clean).to include("Policy outcome:", "clean")
    expect(advisory_status).to be_success
    expect(advisory).to include("Policy outcome:", "review_required", "advisory", "review_note")
  end

  it "fails the trusted step for a size policy blocker without printing finding paths" do
    output, _error, status = run_review_step(review_report("policy_failure", 3), 3)

    expect(status).not_to be_success
    expect(output).to include("Policy outcome:", "policy_failure", "size_growth", "size policy blocker")
    expect(output).not_to include("/sensitive/path")
  end

  it "fails closed when the trusted review report is malformed or the tool is unavailable" do
    malformed, _error, malformed_status = run_review_step("{", 4)
    unavailable, _unavailable_error, unavailable_status = run_review_step("", 127, bundle: false)

    expect(malformed_status).not_to be_success
    expect(malformed).to include("Review tool unavailable (exit 4)")
    expect(unavailable_status).not_to be_success
    expect(unavailable).to include("Review tool unavailable (exit 127)")
  end

  it "accepts known incomplete-scope reasons and rejects unknown reason codes" do
    report = JSON.parse(review_report("review_required", 2))
    report["complete"] = false
    report["recommendation"] = {"action" => "manual_review",
      "reason_codes" => %w[analysis_incomplete layout_incomplete unmapped_sources unsupported_executable]}
    accepted, _, accepted_status = run_review_step(JSON.generate(report), 2)
    report["recommendation"]["reason_codes"] = ["run-shell"]
    rejected, _, rejected_status = run_review_step(JSON.generate(report), 2)

    expect(accepted_status).to be_success, accepted
    expect(rejected_status).not_to be_success
    expect(rejected).to include("could not validate the trusted review report")
  end

  def review_report(result, status)
    blocker = status == 3
    finding = {
      "code" => (blocker ? "size_growth" : "review_note"),
      "severity" => (blocker ? "error" : "advisory"),
      "location" => {"path" => "/sensitive/path"}
    }
    findings = status.zero? ? [] : [finding]
    JSON.generate({
      "schema_version" => 1, "command" => "review", "complete" => true, "result" => result,
      "exit_code" => status, "base" => "a" * 40, "changed_count" => 1,
      "recommendation" => {"action" => "selected_targets", "reason_codes" => []},
      "verification" => {"executed" => false, "selected_targets" => 1, "eligible_spec_count" => 4},
      "finding_summary" => {"total" => findings.size},
      "findings" => {"total" => findings.size, "omitted" => 0, "examples" => findings}
    })
  end

  def run_review_step(report, review_status, bundle: true)
    Dir.mktmpdir do |directory|
      bin = File.join(directory, "bin")
      Dir.mkdir(bin)
      File.symlink(RbConfig.ruby, File.join(bin, "ruby"))
      write_fake_bundle(bin) if bundle
      run = YAML.safe_load(example, aliases: true).fetch("jobs").fetch("activeimpact").fetch("steps")
        .find { |step| step["name"] == "Review pull request and write bounded summary" }.fetch("run")
      summary = File.join(directory, "summary.md")
      environment = {
        "PATH" => bin, "GITHUB_WORKSPACE" => directory, "RUNNER_TEMP" => directory,
        "GITHUB_STEP_SUMMARY" => summary, "ACTIVEIMPACT_BASE" => "a" * 40,
        "FAKE_REVIEW_JSON" => report, "FAKE_REVIEW_STATUS" => review_status.to_s
      }
      stdout, stderr, status = Open3.capture3(environment, "/bin/bash", "-c", run)
      [stdout + File.read(summary), stderr, status]
    end
  end

  def write_fake_bundle(directory)
    script = File.join(directory, "bundle")
    File.write(script, "#!/bin/sh\nprintf '%s' \"$FAKE_REVIEW_JSON\"\nexit \"$FAKE_REVIEW_STATUS\"\n")
    File.chmod(0o755, script)
  end
end
