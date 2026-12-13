# frozen_string_literal: true

require_relative "../../app/helpers/application_helper"

RSpec.describe ApplicationHelper do
  it("provides a shared greeting") do
    expect(described_class.greeting).to eq("Welcome")
  end
end
