# frozen_string_literal: true

require "json"
require "activeimpact/presentation/review"

RSpec.describe ActiveImpact::Presentation::Review do
  it "limits examples without changing severity totals" do
    findings = 8.times.map { |index| {code: "finding_#{index}", severity: "advisory"} }
    report = {finding_summary: {total: 8, highest_severity: "advisory"}, findings: findings}

    full = JSON.parse(described_class.new(report).render)
    summary = JSON.parse(described_class.new(report).render(summary: true))

    expect(summary.fetch("findings")).to include("total" => 8, "omitted" => 3)
    expect(summary.dig("findings", "examples")).to eq(full.fetch("findings").first(5))
    expect(summary.fetch("finding_summary")).to eq(full.fetch("finding_summary"))
    expect(summary.fetch("corrective_feedback")).to eq(full.fetch("corrective_feedback"))
  end

  it "keeps the blocker and material scope gap in a bounded summary" do
    findings = 8.times.map { |index| {code: "finding_#{index}", severity: "advisory"} }
    findings << {code: "analysis_incomplete", severity: "advisory"}
    findings.unshift({code: "size_growth", severity: "error"})
    findings.unshift({code: "verification_failed", severity: "error"})
    findings.each { |finding| finding[:evidence] = {detail: "🧪" * 500} }
    report = {finding_summary: {total: findings.size}, findings: findings}

    summary = JSON.parse(described_class.new(report).render(summary: true))
    encoded = JSON.generate(summary)
    examples = summary.dig("findings", "examples")

    expect(summary.dig("findings", "total")).to eq(11)
    expect(summary.dig("findings", "omitted")).to eq(6)
    expect(examples.map { |finding| finding.fetch("code") }).to include("verification_failed", "size_growth", "analysis_incomplete")
    expect(examples.size).to eq(5)
    expect(examples.first.dig("evidence", "detail").bytesize).to be <= 240
    expect(encoded).to be_valid_encoding
  end

  it "bounds duplicate detail in corrective feedback and keeps exact next checks" do
    locations = 20.times.map { |index| {path: "components/part_#{index}/app/model.rb", line: index + 1} }
    finding = {code: "duplicate_method_body", severity: "advisory", location: locations.first,
               evidence: {locations: {total: 20, omitted: 10, examples: locations.first(10)}},
               evidence_basis: "static_duplicate_comparison", confidence: "high"}
    report = {findings: [finding], changed_count: 0, worktree: {status: "current"}}

    feedback = JSON.parse(described_class.new(report).render)
    action = feedback.dig("corrective_feedback", "actions", 0)
    expect(action).to include("evidence_basis" => "static_duplicate_comparison", "confidence" => "high",
      "next_check" => "compare_shared_behavior")
    expect(action.dig("evidence", "total")).to eq(20)
    expect(action.dig("evidence", "examples").size).to eq(3)
    expect(JSON.generate(feedback).bytesize).to be < 4096
  end
end
