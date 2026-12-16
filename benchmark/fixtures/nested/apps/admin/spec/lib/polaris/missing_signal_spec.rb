# frozen_string_literal: true

module Polaris
  class Signal; end
end

RSpec.describe "a missing nested constant" do
  it("remains undefined") { expect { Polaris::Signal::Absent }.to raise_error(NameError) }
end
