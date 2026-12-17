RSpec.describe Local::Absolute do
  it("reads the global limit") { expect(described_class.limit).to eq(7) }
end
