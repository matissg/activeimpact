# frozen_string_literal: true

require_relative "../../../lib/polaris/relay"

RSpec.describe Polaris::Relay do
  it("follows the signal") { expect(described_class.status).to eq(:old) }
end
