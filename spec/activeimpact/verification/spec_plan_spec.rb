# frozen_string_literal: true

require "activeimpact/spec_plan"
require_relative "../../support/repository"

RSpec.describe ActiveImpact::Verification::SpecPlan do
  include_context "a local project"

  it "counts a mapped dependent spec as coverage for its source" do
    write("lib/plugins/current.rb", "module Plugins; class Current; end; end")
    write("lib/registry.rb", "class Registry; end")
    write("spec/integration/registry_spec.rb", "RSpec.describe Registry do; end")
    predecessors = {
      "lib/registry.rb" => {target: "lib/plugins/current.rb"},
      "spec/integration/registry_spec.rb" => {target: "lib/registry.rb"}
    }
    plan = described_class.new(root: @root, paths: ["lib/plugins/current.rb"],
      affected: predecessors.keys, predecessors: predecessors)

    expect(plan.targets).to eq(["spec/integration/registry_spec.rb"])
    expect(plan.unmapped).to be_empty
    expect(plan.recommendation({recommend_full_suite: false}).fetch(:action)).to eq("selected_targets")
  end
end
