# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"

RSpec.describe "GitHub Actions pull request workflow" do
  let(:workflow) { File.read(File.expand_path("../../.github/workflows/main.yml", __dir__)) }

  it "uses a read-only trusted analyzer job without PR secrets or write actions" do
    expect(workflow).to include("pull_request:", "contents: read", "path: source", "path: trusted",
      "ref: ${{ github.event.pull_request.base.sha }}", "fetch-depth: 0", "persist-credentials: false")
    expect(workflow).to include('"$GITHUB_WORKSPACE/trusted/exe/activeimpact"', "--trusted-policy")
    expect(workflow).not_to match(/pull_request_target|\$\{\{\s*secrets\.|contents:\s*write|issues:\s*write|pull-requests:\s*write/i)
    expect(workflow).not_to include("render_pull_request_summary.rb", "source/bin/agent/")
  end

  it "keeps the existing Ruby matrix and default task" do
    expect(workflow).to include("build:", "matrix:", "'3.3.14'", "'3.4.13'", "'4.0.10'",
      "bundle exec rake", "bin/agent/validate_impact_summary.rb")
  end

  it "renders only the policy outcome and allowlisted finding labels" do
    expect(workflow).to include("review --base", "--trusted-policy --json --summary", "finding[\"code\"]",
      "finding[\"severity\"]", "findings[\"omitted\"]", "none executed",
      "0|2)", "3) echo \"ActiveImpact review found a size policy blocker.\"")
    expect(workflow).not_to include('finding.fetch("location")', 'finding["location"]')
  end

  it "reports a blocker without rendering a malicious finding path" do
    finding = {code: "size_growth", severity: "error", location: {path: "::warning::bad](/x)"}}
    report = {
      schema_version: 1,
      command: "review",
      complete: true,
      result: "policy_failure",
      exit_code: 3,
      base: "a" * 40,
      changed_count: 1,
      recommendation: {action: "selected_targets", reason_codes: []},
      verification: {executed: false, selected_targets: 1, eligible_spec_count: 4},
      finding_summary: {total: 1},
      findings: {total: 1, omitted: 0, examples: [finding]}
    }
    output, error, status = render_review(JSON.generate(report), review: 3)

    expect(status).to be_success, error
    expect(output).to include("Policy outcome: `policy_failure`", "error `size_growth`")
    expect(output).not_to include("::warning::bad", "(/x)")
  end

  it "fails closed with an unavailable summary for malformed review JSON" do
    output, _error, status = render_review("{", review: 4)

    expect(status).not_to be_success
    expect(output).to include("Review tool unavailable (exit 4)")
  end

  def render_review(report, review: 0)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "review.json")
      File.write(path, report)
      run = YAML.load_file(File.expand_path("../../.github/workflows/main.yml", __dir__), aliases: true)
        .fetch("jobs").fetch("activeimpact").fetch("steps")
        .find { |step| step["name"] == "Review pull request and write bounded summary" }.fetch("run")
      source = run.split("<<'RUBY'\n", 2).fetch(1).split("\nRUBY\n", 2).fetch(0)
      base = "a" * 40
      Open3.capture3(RbConfig.ruby, "-rjson", "-", path, review.to_s, base, stdin_data: source)
    end
  end
end
