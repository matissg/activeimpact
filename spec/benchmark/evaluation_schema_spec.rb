# frozen_string_literal: true

require "json"
require_relative "../../benchmark/evaluation/summarizer"

RSpec.describe ActiveImpactWorkflowEvaluation::Summarizer do
  let(:document) do
    JSON.parse(File.read("benchmark/evaluation/fixtures/synthetic.json"))
  end

  it "rejects prompt and transcript fields instead of retaining them" do
    document["tasks"][0]["prompt"] = "private task text"

    expect { described_class.new(document) }.to raise_error(ArgumentError, "invalid fields at $.tasks[]")
  end

  it "requires missed checks to be part of the assessed checks" do
    run = document.dig("tasks", 0, "runs", 0)
    run["assessed_behavior"] = []
    run["missed_behavior"] = ["correct-total"]

    expect { described_class.new(document) }.to raise_error(ArgumentError, "missed behavior must be assessed")
  end

  it "rejects incomplete condition pairs and inconsistent token counts" do
    incomplete = JSON.parse(File.read("benchmark/evaluation/fixtures/synthetic.json"))
    incomplete["tasks"][0]["runs"].pop
    expect { described_class.new(incomplete) }.to raise_error(ArgumentError, "every task requires all paired runs")

    inconsistent = JSON.parse(File.read("benchmark/evaluation/fixtures/synthetic.json"))
    usage = inconsistent.dig("tasks", 0, "runs", 0, "usage")
    usage["cached_input_tokens"] = usage["input_tokens"] + 1

    expect { described_class.new(inconsistent) }.to raise_error(ArgumentError, "cached input cannot exceed input tokens")
  end
end
