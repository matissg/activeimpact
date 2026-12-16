# frozen_string_literal: true

require "tmpdir"
require "json"
require "open3"
require "rbconfig"
require_relative "../../benchmark/regression/scenario_workspace"

RSpec.describe ActiveImpactRegression::ScenarioWorkspace do
  it "rejects fixture paths outside the checked-in corpus" do
    Dir.mktmpdir("activeimpact-workspace-spec-") do |workspace|
      subject = described_class.new(repository_root: Dir.pwd, workspace: workspace, sequence: 1)
      scenario = {"fixture" => "../.."}

      expect { subject.prepare(scenario) }.to raise_error(RuntimeError, "fixture paths must be relative")
    end
  end

  it "runs the weak direct spec as part of the eighteen example baseline" do
    Dir.mktmpdir("activeimpact-workspace-spec-") do |workspace|
      subject = described_class.new(repository_root: Dir.pwd, workspace: workspace, sequence: 1)
      scenario = {
        "fixture" => "ruby", "root" => ".", "baseline_writes" => {
          "spec/lib/plugins/current_spec.rb" => "require_relative \"../../../lib/plugins/current\"\n\nRSpec.describe Plugins::Current do\n  it(\"returns a status string\") { expect(described_class.call).to be_a(String) }\nend\n"
        }, "writes" => {}, "deletes" => []
      }
      selected, = subject.prepare(scenario)
      report = File.join(workspace, "baseline.json")
      _stdout, stderr, status = Open3.capture3(RbConfig.ruby, Gem.bin_path("rspec-core", "rspec"),
        "--format", "json", "--out", report, chdir: selected)

      expect(status).to be_success, stderr
      expect(JSON.parse(File.read(report)).dig("summary", "example_count")).to eq(18)
    end
  end
end
