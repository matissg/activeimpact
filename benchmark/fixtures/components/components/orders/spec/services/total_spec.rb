# frozen_string_literal: true

require_relative "../../app/services/total"

RSpec.describe Total do
  it("totals two items") { expect(Total.value).to eq(2) }
end
