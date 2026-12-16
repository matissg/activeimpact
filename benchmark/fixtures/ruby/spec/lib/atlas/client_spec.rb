# frozen_string_literal: true

require_relative "../../../lib/atlas/client"

RSpec.describe Atlas::Client do
  it("follows the beacon") { expect(described_class.status).to eq(:old) }
end
