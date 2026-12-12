# frozen_string_literal: true

require "json"
require_relative "../../support/repository"

RSpec.describe "activeimpact inspect" do
  include_context "a local project"

  def inspect_file(*args)
    output, error, status = cli("inspect", *args)
    expect(status).to be_success, error
    output
  end

  def inspect_json(path)
    JSON.parse(inspect_file(path, "--json"))
  end

  it "shows callers, actual test references, dependencies and convention matches without Git" do
    write("app/services/submit.rb", "class Submit; def call; Billing.new; end; end\n")
    write("app/services/billing.rb", "class Billing; end\n")
    write("app/controllers/orders_controller.rb", "class OrdersController; def index; Submit.new; end; end\n")
    write("spec/requests/orders_spec.rb", "Submit.new\n")
    write("spec/services/submit_spec.rb", "# convention only\n")
    before = Dir.glob("**/*", base: @root).sort

    report = inspect_json("app/services/submit.rb")
    expect(report.fetch("schema_version")).to eq(1)
    expect(report.fetch("path")).to eq("app/services/submit.rb")
    expect(report.fetch("constants")).to eq(["Submit"])
    expect(report.fetch("incoming_production_callers").keys).to eq(["app/controllers/orders_controller.rb"])
    expect(report.fetch("incoming_test_references").keys).to eq(["spec/requests/orders_spec.rb"])
    expect(report.fetch("outgoing_dependencies").keys).to eq(["app/services/billing.rb"])
    expect(report.fetch("spec_matches").fetch("spec/services/submit_spec.rb").first).to include("match" => "exact")
    expect(report.fetch("discovery")).to include("file_complete" => true, "project_complete" => true)
    expect(inspect_file("app/services/submit.rb")).to include("Actual incoming spec references", "convention matches", "billing.rb")
    expect(Dir.glob("**/*", base: @root).sort).to eq(before)
  end

  it "rejects directories, missing, excluded, unsupported and out-of-root paths" do
    write("app/services/submit.rb", "class Submit; end\n")
    write("spec/fixtures/data_spec.rb", "Submit.new\n")
    write("notes.md", "not indexed\n")

    {
      "." => "directory",
      "app/services" => "directory",
      "missing.rb" => "does not exist",
      "spec/fixtures/data_spec.rb" => "excluded",
      "notes.md" => "unsupported",
      "../outside.rb" => "Unsafe"
    }.each do |path, message|
      _output, error, status = cli("inspect", path)
      expect(status).not_to be_success
      expect(error.downcase).to include(message.downcase)
    end
  end

  it "rejects a symlink that crosses the analyzed root" do
    write("app/services/submit.rb", "class Submit; end\n")
    outside = Dir.mktmpdir
    File.write(File.join(outside, "external.rb"), "class External; end\n")
    File.symlink(File.join(outside, "external.rb"), File.join(@root, "app/services/external.rb"))

    _output, error, status = cli("inspect", "app/services/external.rb")
    expect(status).not_to be_success
    expect(error).to include("symlink boundary")
  ensure
    FileUtils.remove_entry(outside) if outside && File.exist?(outside)
  end
end
