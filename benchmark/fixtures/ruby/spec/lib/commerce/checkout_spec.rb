# frozen_string_literal: true

require_relative "../../../lib/commerce/checkout"

RSpec.describe Commerce::Checkout do
  it("returns the calculated amount") do
    expect(described_class.call).to eq(11)
  end
end
