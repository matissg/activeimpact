# frozen_string_literal: true

require_relative "../../../lib/atlas/beacon"

RSpec.describe Atlas::Beacon do
  it("returns the original status") { expect(described_class.status).to eq(:old) }
end
