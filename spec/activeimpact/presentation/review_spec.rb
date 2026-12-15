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
end
