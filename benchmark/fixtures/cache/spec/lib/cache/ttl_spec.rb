# frozen_string_literal: true

require_relative "../../../lib/cache/ttl"

RSpec.describe Cache::Ttl do
  it("is positive") { expect(described_class.seconds).to be_positive }
end
