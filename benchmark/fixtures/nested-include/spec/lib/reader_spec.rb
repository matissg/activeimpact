RSpec.describe Local::Reader do
  it("reads the included limit") { expect(described_class.limit).to eq(9) }
end
