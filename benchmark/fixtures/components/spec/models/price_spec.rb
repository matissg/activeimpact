# frozen_string_literal: true

require_relative "../../app/models/price"

RSpec.describe Price do
  it("is positive") { expect(Price.value).to be_positive }
end
