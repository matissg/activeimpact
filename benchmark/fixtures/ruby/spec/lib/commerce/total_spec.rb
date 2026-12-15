# frozen_string_literal: true

require_relative "../../../lib/commerce/total"

RSpec.describe Commerce::Total do
  it("includes the nested tax rate") do
    expect(described_class.call(10)).to eq(11)
  end
end
