# frozen_string_literal: true

require_relative "../../../lib/fanout/record"

RSpec.describe Fanout::Record do
  it("returns the original shared value") { expect(described_class.value).to eq(:old) }
end
