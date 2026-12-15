# frozen_string_literal: true

RSpec.describe "Legacy::Fee" do
  it("provides the legacy fee") do
    require_relative "../../../lib/legacy/fee"
    expect(Legacy::Fee.call).to eq(1)
  end
end
