# frozen_string_literal: true

require "activeimpact/architecture/comparison"

RSpec.describe ActiveImpact::Architecture::Comparison do
  it "normalizes fixed fields while preserving dynamic string keys, false and zero" do
    normalized = ActiveImpact::Architecture::ComparisonSnapshot.normalize(snapshot(:symbol))

    expect(normalized[:complete]).to be(false)
    expect(normalized[:totals][:application][:physical_lines]).to eq(0)
    expect(normalized[:groups].keys).to eq(["app/custom+group"])
    expect(normalized[:warnings]).to eq("untrusted-warning-name" => 1)
  end

  it "accepts alpha snapshots and rejects colliding fixed fields" do
    expect(ActiveImpact::Architecture::ComparisonSnapshot.normalize(snapshot(:string))[:groups].keys)
      .to eq(["app/custom+group"])
    expect { ActiveImpact::Architecture::ComparisonSnapshot.normalize(snapshot(:symbol).merge("complete" => true)) }
      .to raise_error(ArgumentError, "Architecture metrics contain colliding keys")
  end

  def snapshot(key_type)
    categories = %i[application library tests specs test_support templates configuration migrations other]
    metrics = %i[files physical_lines ruby_files ruby_lines template_files template_lines methods long_methods max_decisions]
    group = wire_fields(metrics.to_h { |name| [name, 0] }.merge(max_method: nil), key_type)
    totals = wire_fields({indexed_files: 0, physical_lines: 0, methods: 0, long_methods: 0}, key_type)
    categories.each do |name|
      totals[wire_key(name, key_type)] = wire_fields({files: 0, physical_lines: 0}, key_type)
    end
    {
      wire_key(:analyzer_version, key_type) => "0.1.0.alpha.4", wire_key(:complete, key_type) => false,
      wire_key(:groups, key_type) => {"app/custom+group" => group},
      wire_key(:reachability, key_type) => wire_fields(%i[reachable dynamic_only spec_only without_references].to_h { |name| [name, 0] }, key_type),
      wire_key(:relationships, key_type) => [], wire_key(:totals, key_type) => totals,
      wire_key(:warnings, key_type) => {"untrusted-warning-name" => 1}
    }
  end

  def wire_fields(values, key_type)
    return values if key_type == :symbol
    values.to_h { |name, value| [name.to_s, value] }
  end

  def wire_key(name, key_type)
    (key_type == :symbol) ? name : name.to_s
  end
end

RSpec.describe ActiveImpact::Architecture::ComparisonMetrics do
  it "labels a decision delta as matched only when path and method identity agree" do
    comparison = described_class.allocate
    matched = {metrics: {max_decisions: {before: 2, after: 3, delta: 1}},
               baseline_max_method: {path: "lib/order.rb", line: 4, name: "Order#submit"},
               current_max_method: {path: "lib/order.rb", line: 4, name: "Order#submit"}}
    different = matched.merge(current_max_method: {path: "lib/order.rb", line: 8, name: "Order#retry"})

    expect(comparison.send(:decision_signal, matched)).to eq("matched method lib/order.rb:4 (Order#submit) decisions changed from 2 to 3 (+1)")
    expect(comparison.send(:decision_signal, different)).to include("maximum method decisions changed", "Order#submit", "Order#retry")
  end
end
