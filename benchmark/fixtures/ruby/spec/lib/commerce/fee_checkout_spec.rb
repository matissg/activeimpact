# frozen_string_literal: true

require_relative "../../../lib/commerce/fee_checkout"

RSpec.describe Commerce::FeeCheckout do
  it("returns the fee") do
    expect(described_class.call).to eq(1)
  end
end
