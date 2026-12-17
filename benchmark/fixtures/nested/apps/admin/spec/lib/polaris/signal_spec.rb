# frozen_string_literal: true

require_relative "../../../lib/polaris/signal"

RSpec.describe Polaris::Signal do
  it("returns the original status") { expect(described_class.status).to eq(:old) }
end
