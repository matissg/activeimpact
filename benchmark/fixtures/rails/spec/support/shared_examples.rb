# frozen_string_literal: true

RSpec.shared_examples "a valid invoice route" do
  it("routes invoices to the show action") do
    expect(ROUTES.fetch("/invoices")).to eq("invoices#show")
  end
end
