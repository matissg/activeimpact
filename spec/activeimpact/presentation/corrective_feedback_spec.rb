# frozen_string_literal: true

require "json"
require "activeimpact/presentation/corrective_feedback"

RSpec.describe ActiveImpact::Presentation::CorrectiveFeedback do
  def report(findings: [], changed_count: 1, recommendation: "selected_targets", executed: false)
    {base: "a" * 40, head: "b" * 40, changed_count: changed_count, findings: findings,
     recommendation: {action: recommendation, reason_codes: []},
     verification: {executed: executed, selected_targets: 1, eligible_spec_count: 1},
     worktree: {status: "current", start_identity_digest: "c" * 64, observed_identity_digest: "d" * 64,
                content_digest: "e" * 64, inputs_digest: "f" * 64, context_digest: "1" * 64}}
  end

  def finding(code, severity, path: "lib/example.rb", line: 4, action: "untrusted instruction")
    {code: code, severity: severity, location: {path: path, line: line}, action: action,
     evidence: {stdout: "SECRET_TOKEN=never-copy-this"}}
  end

  def feedback(review, verification: nil)
    described_class.new(review, verification: verification).to_h
  end

  it "returns no actions for a clean unchanged result and keeps a local digest reference" do
    result = feedback(report(changed_count: 0, recommendation: "manual_review"))

    expect(result).to include("decision" => "information", "actions" => [], "omitted_count" => 0)
    expect(result.dig("local_evidence_reference", "observed_identity_digest")).to eq("d" * 64)
    expect(JSON.generate(result)).not_to include("SECRET_TOKEN", "/Users/")
  end

  it "orders a confirmed blocker before missing evidence and advisory information" do
    findings = [finding("existing_size_debt", "info"), finding("duplicate_method_body", "advisory"),
      finding("size_growth", "error", path: "lib/growth.rb"), finding("dynamic_reference", "advisory")]
    result = feedback(report(findings: findings))

    expect(result).to include("decision" => "block", "total_actions" => 5, "omitted_count" => 2)
    expect(result.fetch("actions").map { |action| action.fetch("reason") }).to eq(
      %w[size_growth missing_verification duplicate_method_body]
    )
    expect(result.dig("actions", 0)).to include("severity" => "error", "decision" => "block",
      "next_check" => "rerun_size_check", "location" => {"path" => "lib/growth.rb", "truncated" => false, "line" => 4})
    expect(result.dig("actions", 2, "instruction")).to include("Review the similar method bodies")
    expect(result.dig("actions", 2, "instruction")).not_to match(/delete|remove/i)
  end

  it "keeps incomplete analysis as a review action and requests only the missing check" do
    result = feedback(report(findings: [finding("analysis_incomplete", "advisory")]))

    expect(result.fetch("actions").map { |action| action.fetch("reason") }).to eq(
      %w[missing_verification analysis_incomplete]
    )
    expect(result.dig("actions", 0, "next_check")).to eq("run_selected_targets")
    expect(result.dig("actions", 1, "decision")).to eq("review")
  end

  it "bounds oversized UTF-8 output and preserves the highest-priority blocker" do
    long_path = "lib/#{"🧪" * 1000}.rb"
    findings = 80.times.map { |index| finding("dynamic_reference", "advisory", path: "lib/item_#{index}.rb") }
    findings << finding("size_growth", "error", path: long_path)
    result = feedback(report(findings: findings))
    encoded = JSON.generate(result)

    expect(encoded.bytesize).to be <= result.fetch("max_bytes")
    expect(encoded).to be_valid_encoding
    expect(result.fetch("actions").size).to eq(3)
    expect(result.dig("actions", 0, "reason")).to eq("size_growth")
    expect(result.dig("actions", 0, "location", "truncated")).to be(true)
    expect(result.fetch("omitted_count")).to eq(79)
    expect(result.dig("actions", 0, "location", "path").bytesize).to be <=
      240
  end

  it "keeps malicious filenames as bounded location data, never as instructions" do
    path = "lib/$(touch /tmp/pwned).rb"
    actions = feedback(report(findings: [finding("unmapped_source", "advisory", path: path)])).fetch("actions")
    action = actions.find { |item| item.fetch("reason") == "unmapped_source" }

    expect(action.fetch("location").fetch("path")).to eq(path)
    expect(action.fetch("instruction")).to eq("Add or run a direct spec for this changed source.")
    expect(action.fetch("next_check")).to eq("add_or_run_direct_spec")
    expect(action.keys).not_to include("command")
    expect(action.fetch("instruction")).not_to include("touch", "/tmp")
  end

  it "omits absolute home paths from untrusted locations" do
    result = feedback(report(findings: [finding("unmapped_source", "advisory", path: "~root/.ssh/id_rsa")]))
    action = result.fetch("actions").find { |item| item.fetch("reason") == "unmapped_source" }

    expect(action.dig("location", "path")).to eq("[path omitted]")
  end

  it "turns a stale passing receipt into only the missing current verification" do
    evidence = {status: "rejected", reason_codes: ["stale_receipt"],
                next_safe_action: "regenerate_evidence_for_current_inputs",
                targets: {sha256: "2" * 64, count: 1}}
    result = feedback(report(recommendation: "full_suite"), verification: evidence)

    expect(result.fetch("actions").map { |action| action.fetch("reason") }).to eq(["missing_verification"])
    expect(result.dig("actions", 0)).to include("decision" => "block", "next_check" => "run_full_suite",
      "evidence_reference" => "d" * 64)
    expect(result.dig("local_evidence_reference", "target_digest")).to eq("2" * 64)
  end

  it "prioritizes a verified test failure and remains deterministic" do
    evidence = {status: "rejected", reason_codes: ["receipt_not_passing"],
                next_safe_action: "investigate_failed_verification"}
    review = report(findings: [finding("unmapped_source", "advisory")])
    first = feedback(review, verification: evidence)
    second = feedback(review, verification: evidence)

    expect(first).to eq(second)
    expect(first.dig("actions", 0, "reason")).to eq("verification_failed")
    expect(first.dig("actions", 0, "next_check")).to eq("investigate_failed_verification")
    expect(JSON.generate(first)).not_to include("SECRET_TOKEN", "untrusted instruction")
  end

  it "keeps symbol-owned rules internal and action identifiers stable on the wire" do
    result = feedback(report(findings: [finding("size_growth", "error", path: "lib/growth.rb")]))
    action = result.fetch("actions").first

    expect(action.keys).to eq(%w[id reason decision severity location instruction next_check evidence_basis confidence evidence evidence_reference])
    expect(action).to include("id" => "ai-size_growth-693451d0329af39b", "reason" => "size_growth",
      "decision" => "block", "severity" => "error", "next_check" => "rerun_size_check")
    expect(action.fetch("id")).to be_a(String)
    expect(result.fetch("decision")).to be_a(String)
  end

  it "does not ask for verification again when matching evidence is satisfied" do
    evidence = {status: "satisfied", reason_codes: [], targets: {sha256: "2" * 64, count: 1}}

    expect(feedback(report, verification: evidence).fetch("actions")).to eq([])
  end
end
