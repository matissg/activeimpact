# frozen_string_literal: true

require_relative "../../lib/label"

RSpec.describe Label do
  it("has text") { expect(described_class.text).not_to be_empty }
end
