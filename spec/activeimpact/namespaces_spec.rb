# frozen_string_literal: true

require "activeimpact/audit"
require "activeimpact/cli"
require_relative "../support/repository"
require "activeimpact/commands/audit"
require "activeimpact/commands/inspect"
require "activeimpact/commands/snapshot"
require "activeimpact/audit/report_writer"
require "activeimpact/verification/spec_plan"
require "activeimpact/verification/scope"

RSpec.describe "ActiveImpact namespaces" do
  it "keeps the existing constants while exposing their responsible namespaces" do
    expect(ActiveImpact::Commands::Audit).to be_a(Class)
    expect(ActiveImpact::Commands::Inspect).to be_a(Class)
    expect(ActiveImpact::Commands::Snapshot).to be_a(Class)
    expect(ActiveImpact::Architecture::Overview).to be_a(Class)
    expect(ActiveImpact::Architecture::Snapshot).to be_a(Class)
    expect(ActiveImpact::Architecture::Comparison).to be_a(Class)
    expect(ActiveImpact::Architecture::GroupMetrics).to be_a(Class)
    expect(ActiveImpact::Architecture::SourceGroup).to be_a(Class)
    expect(ActiveImpact::Architecture::ReviewLeads).to be_a(Class)
    expect(ActiveImpact::Verification::SpecPlan).to be_a(Class)
    expect(ActiveImpact::Presentation::ReportWriter).to be(ActiveImpact::Audit::ReportWriter)
    expect(ActiveImpact::Audit.test?("spec/models/order_spec.rb")).to be(true)
    expect(ActiveImpact::Audit.test?("app/services/orders/submit.rb")).to be(false)
  end
end

RSpec.describe "ActiveImpact Ruby entry points" do
  include_context "a Git project"

  {
    "activeimpact/verification" => 'ActiveImpact::Verification.new(Struct.new(:base).new("ref"), Struct.new(:targets).new([])).run',
    "activeimpact/spec_plan" => <<~CODE,
      plan = ActiveImpact::SpecPlan.new(Struct.new(:root, :paths).new(".", ["lib/client.rb", "lib/gap.rb"]), affected: ["spec/extra_spec.rb"])
      expected = {targets: ["spec/client_spec.rb", "spec/extra_spec.rb"], unmapped: ["lib/gap.rb"],
                  mappings: {"lib/client.rb" => ["spec/client_spec.rb"], "lib/gap.rb" => [], "spec/extra_spec.rb" => ["spec/extra_spec.rb"]}}
      abort plan.to_h.inspect unless plan.class == ActiveImpact::SpecPlan && plan.targets == expected[:targets] &&
        plan.mappings == expected[:mappings] && plan.unmapped == expected[:unmapped] && plan.to_h == expected
    CODE
    "activeimpact/verification/spec_plan" => "ActiveImpact::Verification::SpecPlan.new(root: '.', paths: []).targets",
    "activeimpact/verification/scope" => "ActiveImpact::Verification::Scope.new(root: '.', paths: []).to_h",
    "activeimpact/audit/report_writer" => "ActiveImpact::Audit::ReportWriter.instance_method(:write)",
    "activeimpact/presentation/report_writer" => "ActiveImpact::Presentation::ReportWriter.instance_method(:write)"
  }.each do |feature, code|
    it "loads #{feature} independently" do
      write("spec/client_spec.rb")
      write("spec/extra_spec.rb")
      lib = File.expand_path("../../lib", __dir__)
      stdout, error, status = Open3.capture3(RbConfig.ruby, "-I#{lib}", "-r#{feature}", "-e", code, chdir: @root)
      expect(status).to be_success, error
      expect(stdout).to include("RSpec skipped") if feature == "activeimpact/verification"
    end
  end

  it "preserves ordinary Ruby object inspection" do
    expect(ActiveImpact::CLI.new.inspect).to include("ActiveImpact::CLI")
    expect(ActiveImpact::Audit.new(@root).inspect).to include("ActiveImpact::Audit")
  end
end
