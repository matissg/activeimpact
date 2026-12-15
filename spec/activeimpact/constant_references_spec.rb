# frozen_string_literal: true

require "activeimpact/audit"
require_relative "../support/repository"

RSpec.describe ActiveImpact::Audit::ConstantReferences do
  include_context "a local project"

  def report
    ActiveImpact::Audit.new(@root).report
  end

  it "distinguishes qualified, absolute and unknown receivers without falling back to an unrelated class" do
    write("app/models/token.rb", "class Token; end")
    write("app/models/admin/token.rb", "class Admin::Token; end")
    write("app/models/admin.rb", "module Admin; end")
    write("app/services/client.rb", <<~SOURCE)
      Admin.const_get(:Token)
      Object.const_get("Token")
      registry.const_get(:Token)
      Admin.const_get("Missing")
      Admin.const_get("::Token")
      "Admin::Missing".constantize
    SOURCE
    result = report
    expect(result[:warnings]).to contain_exactly("app/services/client.rb:3: unresolved const_get")
    targets = result[:edges].select { |edge| edge[:kind] == :dynamic }.map { |edge| edge.values_at(:line, :target) }
    expect(targets).to eq([[1, "app/models/admin/token.rb"], [2, "app/models/token.rb"], [5, "app/models/token.rb"]])
  end

  it "resolves constant names composed from local literal strings" do
    write("app/models/plugins/current.rb", "module Plugins; class Current; end; end")
    write("app/services/registry.rb", <<~SOURCE)
      class Registry
        def self.load
          constant_name = ["Plugins", "Current"].join("::")
          Object.const_get(constant_name)
        end
      end
    SOURCE

    result = report

    expect(result[:edges]).to include(hash_including(
      source: "app/services/registry.rb", target: "app/models/plugins/current.rb",
      kind: :dynamic, detail: "Plugins::Current"
    ))
    expect(result[:warnings]).to be_empty
  end

  it "does not carry literal local values across conditional control flow" do
    write("app/models/plugins/current.rb", "module Plugins; class Current; end; end")
    write("app/services/registry.rb", <<~SOURCE)
      class Registry
        def self.load(ready)
          if ready
            constant_name = ["Plugins", "Current"].join("::")
          end
          Object.const_get(constant_name)
        end
      end
    SOURCE

    result = report

    expect(result[:edges].none? { |edge| edge[:target] == "app/models/plugins/current.rb" }).to be(true)
    expect(result[:warnings]).to include("app/services/registry.rb:6: unresolved const_get")
  end

  it "limits self.class inference to instance methods and keeps it out of static reachability" do
    write("app/controllers/events_controller.rb", <<~SOURCE)
      class EventsController
        def show = self.class::Handlers::Show.call
        def self.show = self.class::Handlers::Show.call
        def other = loader::Handlers::Show.call
      end
    SOURCE
    write("config/routes.rb", "resources :events")
    write("app/services/show.rb", "class EventsController::Handlers::Show; end")
    result = report
    expect(result[:warnings].size).to eq(2)
    expect(result[:edges]).to include(hash_including(line: 2, kind: :dynamic, target: "app/services/show.rb"))
    expect(result[:files].find { |f| f[:path] == "app/services/show.rb" }[:classification]).to eq(:dynamic_only)
  end

  it "scopes described_class to the current RSpec group, including nested groups and qualified assignments" do
    write("lib/one.rb", "One::CODE = 1")
    write("lib/two.rb", "::Two::CODE = 2")
    write("spec/examples_spec.rb", <<~SOURCE)
      RSpec.describe One do
        context "default" do
          it { described_class::CODE }
        end
        describe Two do
          it { described_class::CODE }
        end
        it { described_class::CODE }
      end
      RSpec.describe "unknown" do
        it { described_class::CODE }
      end
    SOURCE
    result = report
    expect(result[:warnings]).to eq(["spec/examples_spec.rb:11: dynamic constant path"])
    expect(result[:edges].map { |edge| edge.values_at(:line, :target) }).to eq([[3, "lib/one.rb"], [6, "lib/two.rb"], [8, "lib/one.rb"]])
    expect(result[:files].first[:classification]).to eq(:spec_only)
  end

  it "warns when a contextual path has no exact owner and does not seed a job's parent module" do
    write("lib/jobs.rb", "module Jobs; end")
    write("config/recurring.yml", "daily:\n  class: Jobs::Missing")
    write("spec/job_spec.rb", "RSpec.describe Jobs do; it { described_class::Missing }; end")
    result = report
    expect(result[:warnings]).to eq(["spec/job_spec.rb:1: unresolved constant Jobs::Missing"])
    expect(result[:edges].map { |edge| edge[:kind] }).to eq([:constant])
    expect(result[:files].find { |f| f[:path] == "lib/jobs.rb" }[:classification]).to eq(:spec_only)
  end
end
