# frozen_string_literal: true

require_relative "../../benchmark/regression/run"

RSpec.describe ActiveImpactRegression::Run do
  before do
    allow(ActiveImpactRegression::ScenarioRunner).to receive(:new).and_return(double(run: {}))
  end

  it "returns a failing process status when the promotion gate is blocked" do
    expect_run_status("blocked", 1)
  end

  it "returns success when the promotion gate is eligible" do
    expect_run_status("eligible_within_corpus", 0)
  end

  def expect_run_status(gate_status, expected_status)
    report = double(to_h: {promotion_gate: {status: gate_status}})
    allow(ActiveImpactRegression::Report).to receive(:new).and_return(report)

    expect { expect(described_class.new.call).to eq(expected_status) }
      .to output(/#{gate_status}/).to_stdout
  end
end
