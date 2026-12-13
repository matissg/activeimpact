# frozen_string_literal: true

require "tmpdir"
require_relative "../../benchmark/regression/scenario_workspace"

RSpec.describe ActiveImpactRegression::ScenarioWorkspace do
  it "rejects fixture paths outside the checked-in corpus" do
    Dir.mktmpdir("activeimpact-workspace-spec-") do |workspace|
      subject = described_class.new(repository_root: Dir.pwd, workspace: workspace, sequence: 1)
      scenario = {"fixture" => "../.."}

      expect { subject.prepare(scenario) }.to raise_error(RuntimeError, "fixture paths must be relative")
    end
  end
end
