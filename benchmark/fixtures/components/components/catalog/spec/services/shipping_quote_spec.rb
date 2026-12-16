# frozen_string_literal: true

require_relative "../../app/services/shipping_quote"

RSpec.describe ShippingQuote do
  it("returns a quote") { expect(ShippingQuote.value).to eq(9) }
end
