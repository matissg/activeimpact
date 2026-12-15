# frozen_string_literal: true

require_relative "../../lib/registry"

RSpec.describe Registry do
  it("loads a plugin by registry name") do
    expect(described_class.load("current")).to eq("ready")
  end
end
