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

  it "counts each direct spec once by match precedence regardless of input order" do
    write("spec/lib/deep/first_spec.rb")
    write("spec/lib/deep/second_spec.rb")
    write("spec/lib/exact_spec.rb")
    paths = %w[spec/lib/deep/first_spec.rb lib/exact.rb lib/deep/one.rb lib/deep/two.rb]

    [paths, paths.reverse].each do |ordered_paths|
      plan = described_class.new(root: @root, paths: ordered_paths)

      expect(plan.direct_breakdown).to eq(changed: 1, exact: 1, fallback: 1)
      expect(plan.direct_breakdown.values.sum).to eq(plan.direct_targets.size)
      expect(plan.overlap_count).to eq(2)
    end
  end

  it "counts reverse-only specs and callers already covered by a fallback" do
    write("lib/foundation.rb")
    write("spec/lib/foundation_spec.rb")
    write("spec/requests/order_spec.rb")
    predecessor = {"spec/requests/order_spec.rb" => {target: "lib/foundation.rb"}}
    reverse = described_class.new(root: @root, paths: ["lib/foundation.rb"],
      affected: predecessor.keys, predecessors: predecessor)

    expect(reverse.additional_targets).to eq(["spec/requests/order_spec.rb"])
    expect(reverse.caller_overlap_count).to eq(0)

    write("spec/services/shared_spec.rb")
    fallback_predecessor = {"spec/services/shared_spec.rb" => {target: "app/services/order.rb"}}
    overlap = described_class.new(root: @root, paths: ["app/services/order.rb"],
      affected: fallback_predecessor.keys, predecessors: fallback_predecessor)

    expect(overlap.additional_targets).to be_empty
    expect(overlap.caller_overlap_count).to eq(1)
  end
end
