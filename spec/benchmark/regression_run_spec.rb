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

RSpec.describe ActiveImpactRegression::ScenarioRunner do
  it "rejects a full comparison that omits a component spec from its run list" do
    path = File.expand_path("../../benchmark/fixtures/suite_manifests.json", __dir__)
    manifest = JSON.parse(File.read(path)).fetch("components")
    manifest["spec_paths"].delete("components/orders/spec/services/total_spec.rb")
    manifests = {"components" => manifest}
    scenario = {
      "name" => "component-manifest-omission",
      "fixture" => "components",
      "suite_manifest" => "components",
      "root" => ".",
      "writes" => {},
      "deletes" => [],
      "expected_failures" => [],
      "relevant_specs" => [],
      "expected_action" => "manual_review"
    }

    Dir.mktmpdir("activeimpact-o6-") do |workspace|
      runner = described_class.new(repository_root: File.expand_path("../../", __dir__),
        workspace: workspace, suite_manifests: manifests)
      expect { runner.run(scenario) }.to raise_error(RuntimeError, /RSpec example inventory mismatch/)
    end
  end

  it "rejects a cache reference run that omits a discovered cache spec" do
    path = File.expand_path("../../benchmark/fixtures/suite_manifests.json", __dir__)
    manifest = JSON.parse(File.read(path)).fetch("cache")
    manifest["spec_paths"].delete("spec/lib/cache/ttl_spec.rb")
    manifests = {"cache" => manifest}
    scenario = {
      "name" => "cache-manifest-omission",
      "fixture" => "cache",
      "suite_manifest" => "cache",
      "root" => ".",
      "writes" => {},
      "deletes" => [],
      "expected_failures" => [],
      "relevant_specs" => [],
      "expected_action" => "manual_review"
    }

    Dir.mktmpdir("activeimpact-cache-manifest-") do |workspace|
      runner = described_class.new(repository_root: File.expand_path("../../", __dir__),
        workspace: workspace, suite_manifests: manifests)
      expect { runner.run(scenario) }.to raise_error(RuntimeError, /RSpec example inventory mismatch/)
    end
  end
end
