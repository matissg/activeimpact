# frozen_string_literal: true

require "json"
require_relative "../../benchmark/evaluation/summarizer"

RSpec.describe ActiveImpactWorkflowEvaluation::Summarizer do
  let(:document) do
    JSON.parse(File.read("benchmark/evaluation/fixtures/synthetic.json"))
  end

  subject(:report) { described_class.new(document).to_h }

  it "keeps failed runs and timeouts in each condition's pass denominator" do
    baseline = report.dig(:conditions, "baseline", :outcomes)

    expect(baseline).to include(passed: 3, failed: 2, timeout: 1, total: 6, pass_rate: 0.5)
    expect(report.dig(:conditions, "agents_only", :behavioral_gate, :outcome)).to eq("failed")
    expect(report.dig(:comparisons, 0, :behavioral_outcome)).to eq("failed")
    expect(report.dig(:conditions, "guidance_with_hooks", :behavioral_gate, :outcome)).to eq("passed")
    expect(report.dig(:comparisons, 0, :metrics, :input_tokens, :mean_delta)).to be < 0
  end

  it "keeps missing usage distinct from zero and counts cached input only as a subset" do
    guidance = report.dig(:conditions, "agents_only", :metrics)

    expect(guidance[:interventions]).to include(observed: 6, missing: 0, sum: 5)
    expect(guidance[:input_tokens]).to include(observed: 6, missing: 0, sum: 8350)
    expect(guidance[:cached_input_tokens]).to include(observed: 5, missing: 1, sum: 3000)
    expect(report[:token_accounting][:cached_input_tokens]).to include("never added again")
  end

  it "reports task-paired deltas, sample sizes and a deterministic uncertainty interval" do
    improvement = report.dig(:comparisons, 1, :metrics, :pass_rate)

    expect(improvement).to include(unit: "percentage_points", sample_size: 3, paired_runs: 6, mean_delta: 50.0)
    expect(improvement[:confidence_interval]).to include(method: "95% percentile bootstrap over tasks")
    expect(described_class.new(document).to_h.dig(:comparisons, 1, :metrics, :pass_rate)).to eq(improvement)
  end

  it "marks unassessed acceptance checks separately from a zero miss rate" do
    baseline = report.dig(:conditions, "baseline", :missed_behavior)
    guided = report.dig(:conditions, "guidance_with_hooks", :missed_behavior)

    expect(baseline).to include(completed_checks: 10, missed_checks: 2, assessed_checks: 12,
      unassessed_checks: 2, incomplete_runs: 1)
    expect(guided).to include(completed_checks: 14, missed_checks: 0, assessed_checks: 14,
      unassessed_checks: 0, incomplete_runs: 0, rate: 0.0)
  end

  it "counts only the checks actually assessed before a timeout" do
    timeout = report[:paired_results].find { |row| row[:task] == 1 && row[:replicate] == 2 }

    expect(timeout.dig(:conditions, "baseline")).to include(status: "timeout", assessed_checks: 1, missed_checks: 0)
  end

  it "does not expose task IDs or private starting revisions in the report" do
    document["data_class"] = "private_local"
    json = JSON.generate(described_class.new(document).to_h)

    expect(json).not_to include("checkout-total", document.dig("protocol", "starting_revision"))
  end

  it "keeps an entirely missing measure unknown in both summaries and paired deltas" do
    document.fetch("tasks").each do |task|
      task.fetch("runs").each { |run| run["elapsed_seconds"] = nil }
    end
    summary = described_class.new(document).to_h

    expect(summary.dig(:conditions, "baseline", :metrics, :elapsed_seconds)).to include(observed: 0, missing: 6, sum: nil, mean: nil)
    expect(summary.dig(:comparisons, 0, :metrics, :elapsed_seconds)).to include(sample_size: 0, paired_runs: 0, mean_delta: nil,
      confidence_interval: nil)
  end
end
