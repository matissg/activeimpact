# frozen_string_literal: true

require "activeimpact/review"

RSpec.describe ActiveImpact::Review do
  it "summarizes findings by severity in a stable priority order" do
    findings = %w[info advisory error advisory].map { |severity| {severity: severity} }

    expect(described_class.summarize(findings)).to eq(
      total: 4, highest_severity: "error", by_severity: {"error" => 1, "advisory" => 2, "info" => 1}
    )
  end

  it "returns a fixed analysis failure without echoing input" do
    report = described_class.failure

    expect(report).to include(result: "analysis_failure", exit_code: 4, complete: false)
    expect(report.dig(:comparison, :available)).to be(false)
    expect(report.dig(:findings, 0, :action)).to eq("Retry with a valid explicit base and readable project inputs.")
  end
end
