# frozen_string_literal: true

require_relative "../../../lib/admin/user"

RSpec.describe Admin::User do
  it("has an operator role") do
    expect(described_class.role).to eq("operator")
  end
end
