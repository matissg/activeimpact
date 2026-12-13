# frozen_string_literal: true

require_relative "../../benchmark/regression/metric_summary"

RSpec.describe ActiveImpactRegression::MetricSummary do
  it "reports an empty denominator as unknown" do
    summary = described_class.new([])

    expect(summary.send(:ratio_summary, 0, 0)).to eq(numerator: 0, denominator: 0, rate: nil)
  end
end
