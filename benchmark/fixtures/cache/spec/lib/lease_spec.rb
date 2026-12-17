# frozen_string_literal: true

require_relative "../../lib/lease"

RSpec.describe Lease do
  it("lasts thirty seconds") { expect(described_class.seconds).to eq(30) }
end
