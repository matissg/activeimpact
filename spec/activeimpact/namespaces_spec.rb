# frozen_string_literal: true

require "activeimpact/audit"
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
    expect(ActiveImpact::Verification::Runner).to be(ActiveImpact::Verification)
    expect(ActiveImpact::Verification::SpecPlan).to be_a(Class)
    expect(ActiveImpact::Presentation::ReportWriter).to be(ActiveImpact::Audit::ReportWriter)
    expect(ActiveImpact::Audit.test?("spec/models/order_spec.rb")).to be(true)
    expect(ActiveImpact::Audit.test?("app/services/orders/submit.rb")).to be(false)
  end
end
