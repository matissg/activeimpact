# frozen_string_literal: true

require "json"
require_relative "../support/repository"

RSpec.describe "Change impact" do
  include_context "a Git project"

  def impact(*args)
    output, error, status = cli("impact", "--json", *args)
    expect(status).to be_success, error
    JSON.parse(output)
  end

  it "follows reverse edges and finds indirect specs for a deleted class without following unrelated callees" do
    source = write("app/services/helper.rb", "class Formatter; end")
    write("app/interactions/reports/build.rb", "class Build; def call; Formatter.new; Clock.new; end; end")
    write("app/models/clock.rb", "class Clock; end")
    write("app/jobs/report_job.rb", "class ReportJob; def perform; Build.new.call; end; end")
    write("config/recurring.yml", "daily:\n  class: ReportJob\n")
    write("spec/reports/report_spec.rb", "ReportJob.new")
    write("spec/reports/other_spec.rb", "Clock.new")
    commit
    File.delete(source)
    result = impact
    expect(result.fetch("affected")).to eq(%w[app/interactions/reports/build.rb app/jobs/report_job.rb app/services/helper.rb config/recurring.yml spec/reports/report_spec.rb])
    expect(result.fetch("targets")).to eq(["spec/reports/report_spec.rb"])
    expect(result.fetch("edges")).to include(hash_including("kind" => "scheduled", "target" => "app/jobs/report_job.rb"))
  end

  it "links changed names to callers at either revision and merges direct and inferred targets" do
    write("lib/client.rb", "class OldClient; end")
    write("spec/legacy_spec.rb", "OldClient.new")
    write("spec/current_spec.rb", "Client.new")
    write("spec/client_spec.rb", "")
    commit
    write("lib/client.rb", "class Client; end")
    expect(impact.fetch("targets")).to eq(%w[spec/client_spec.rb spec/current_spec.rb spec/legacy_spec.rb])
  end

  it "selects a spec for a changed nested class reached through described_class" do
    write("lib/export.rb", "class Export; end")
    write("lib/export/csv.rb", "class Export::Csv; end")
    write("spec/reports_spec.rb", "RSpec.describe Export do; it { described_class::Csv.new }; end")
    write("spec/unrelated_spec.rb", "Export.new")
    commit
    write("lib/export/csv.rb", "class Export::Csv; def call = :csv; end")
    expect(impact.fetch("targets")).to eq(["spec/reports_spec.rb"])
  end
end
