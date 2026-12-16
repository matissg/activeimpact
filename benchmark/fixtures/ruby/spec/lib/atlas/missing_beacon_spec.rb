# frozen_string_literal: true

module Atlas
  class Beacon; end
end

RSpec.describe "a missing nested constant" do
  it("remains undefined") { expect { Atlas::Beacon::Unknown }.to raise_error(NameError) }
end
