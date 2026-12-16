# frozen_string_literal: true

require_relative "../../benchmark/regression/metric_summary"

RSpec.describe ActiveImpactRegression::MetricSummary do
  it "reports an empty denominator as unknown" do
    summary = described_class.new([])

    expect(summary.send(:ratio_summary, 0, 0)).to eq(numerator: 0, denominator: 0, rate: nil)
  end

  it "keeps calibration misses out of normal failure outcomes" do
    failure = "spec/integration/registry_spec.rb|Registry loads a plugin by registry name"
    scenario = {"name" => "calibration", "risk" => "high", "expected_failures" => [failure],
                "relevant_specs" => []}
    normal = result(scenario, nil, "manual_review", [], [failure])
    calibrations = %w[miss_detector high_risk_gate].map do |name|
      result(scenario, name, "selected_targets", [], [failure])
    end

    summary = described_class.new([normal, *calibrations]).to_h

    expect(summary.dig(:metrics, :failures)).to eq(caught: 0, escalated: 0, manual: 1, missed: 0, total: 1)
    expect(summary.dig(:metrics, :case_outcomes)).to include("manual" => 1, "escalated" => 0, "skipped" => 0, "invalid" => 0)
    expect(summary.dig(:metrics, :safe_failure_recall)).to include(numerator: 1, denominator: 1, rate: 1.0)
    expect(summary.dig(:calibration, :missed_failures)).to eq([failure])
  end

  it "counts full-suite, manual, skipped and invalid cases separately" do
    failure = "spec/models/item_spec.rb|Item returns a value"
    manual = result(scenario("manual", [failure]), nil, "manual_review", [], [failure])
    escalated = result(scenario("full-suite", [failure]), nil, "full_suite", [], [failure])
    skipped = result(scenario("skipped", []), nil, "selected_targets", [], [])
    invalid = result(scenario("invalid", []), nil, "selected_targets", [], [])
    invalid[:selected][:mode] = :invalid
    calibration_scenario = {"name" => "calibration", "risk" => "high", "expected_failures" => [failure],
                            "relevant_specs" => []}
    calibrations = %w[miss_detector high_risk_gate].map do |name|
      result(calibration_scenario, name, "selected_targets", [], [failure])
    end

    metrics = described_class.new([manual, escalated, skipped, invalid, *calibrations]).to_h.fetch(:metrics)

    expect(metrics.fetch(:failures)).to eq(caught: 0, escalated: 1, manual: 1, missed: 0, total: 2)
    expect(metrics.fetch(:case_outcomes)).to eq(
      "caught" => 0, "clean" => 0, "escalated" => 1, "invalid" => 1,
      "manual" => 1, "missed" => 0, "skipped" => 1
    )
    expect(metrics.fetch(:skipped_cases)).to eq(1)
    expect(metrics.fetch(:invalid_runs)).to eq(1)
  end

  def scenario(name, failures)
    {"name" => name, "risk" => "normal", "expected_failures" => failures, "relevant_specs" => []}
  end

  def result(scenario, calibration, action, selected_failures, full_failures)
    {scenario: scenario, calibration: calibration,
     plan: {"recommendation" => {"action" => action}, "eligible_spec_count" => 1,
            "changed" => [], "unmapped" => [], "unsupported" => [], "targets" => []},
     selected: {failures: selected_failures, mode: :skipped}, full: {failures: full_failures}}
  end
end
