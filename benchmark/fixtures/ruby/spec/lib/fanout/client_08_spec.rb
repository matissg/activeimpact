# frozen_string_literal: true

require_relative "../../../lib/fanout/clients"

RSpec.describe Fanout::Client08 do
  it("returns the original shared value") { expect(described_class.value).to eq(:old) }
end
