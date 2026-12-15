# frozen_string_literal: true

require_relative "../../config/routes"
require_relative "../../app/controllers/invoices_controller"
require_relative "../../app/helpers/application_helper"

RSpec.describe "Invoices" do
  include_examples "a valid invoice route"

  it("renders the invoice title") do
    template = File.read("app/views/invoices/show.html.erb")
    expect(ERB.new(template).result).to include("<h1>Invoice</h1>")
  end

  it("uses the application helper") do
    expect(ApplicationHelper.greeting).to eq("Welcome")
  end
end
