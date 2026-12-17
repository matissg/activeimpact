RSpec.describe Local::Defaults do
  it("is positive") { expect(described_class::LIMIT).to be_positive }
end
