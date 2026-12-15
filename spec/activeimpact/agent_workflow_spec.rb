# frozen_string_literal: true

require "json"
require "open3"
require_relative "../support/repository"

RSpec.describe "Agent architecture review workflow" do
  include_context "a local project"

  def git(*args)
    output, error, status = Open3.capture3("git", *args, chdir: @root)
    raise error unless status.success?
    output.strip
  end

  def commit
    git("add", ".")
    git("commit", "--quiet", "-m", "Fixture")
    git("rev-parse", "HEAD")
  end

  def legacy_source
    "class LegacyOrder\n  def untouched\n" + ("    true\n" * 16) + "  end\nend\n"
  end

  def behavior_specs
    bundlefile = File.expand_path("../../Gemfile", __dir__)
    output, error, status = Open3.capture3({"BUNDLE_GEMFILE" => bundlefile}, "bundle", "exec", "rspec",
      "--options", File::NULL, File.join(@root, "spec"), chdir: @root)
    expect(status).to be_success, output + error
  end

  def comparison(path)
    output, error, status = cli("snapshot", "--json", "--compare", path)
    expect(status).to be_success, error
    JSON.parse(output).fetch("comparison")
  end

  it "uses observed dependencies and callers to revise a working design" do
    git("init", "--quiet", "-b", "main")
    git("config", "user.name", "Fixture")
    git("config", "user.email", "fixture@example.test")
    write("shop/app/models/pricing_rule.rb", "class PricingRule; def self.apply(amount); amount * 1.1; end; end\n")
    write("shop/app/services/order_submission.rb", <<~SOURCE)
      require_relative "../models/pricing_rule"
      class OrderSubmission
        def self.call(amount)
          PricingRule.apply(amount)
        end
      end
    SOURCE
    write("shop/app/controllers/orders_controller.rb", <<~SOURCE)
      require_relative "../services/order_submission"
      class OrdersController
        def create(amount)
          OrderSubmission.call(amount)
        end
      end
    SOURCE
    write("shop/spec/models/pricing_rule_spec.rb", <<~SOURCE)
      require_relative "../../app/models/pricing_rule"
      RSpec.describe PricingRule do
        it { expect(described_class.apply(100)).to be_within(0.001).of(110) }
      end
    SOURCE
    write("shop/spec/services/order_submission_spec.rb", <<~SOURCE)
      require_relative "../../app/services/order_submission"
      RSpec.describe OrderSubmission do
        it { expect(described_class.call(100)).to be_within(0.001).of(110) }
      end
    SOURCE
    write("shop/spec/controllers/orders_controller_spec.rb", <<~SOURCE)
      require_relative "../../app/controllers/orders_controller"
      RSpec.describe OrdersController do
        it { expect(described_class.new.create(100)).to eq(OrderSubmission.call(100)) }
      end
    SOURCE
    write("shop/app/models/legacy_order.rb", legacy_source)
    write("shop/spec/models/legacy_order_spec.rb", <<~SOURCE)
      require_relative "../../app/models/legacy_order"
      RSpec.describe LegacyOrder do
        it { expect(described_class.new.untouched).to be(true) }
      end
    SOURCE
    base = commit
    @root = File.join(@root, "shop")
    initially_dirty = write("README.md", "An earlier local edit.\n")
    initial_contents = File.read(initially_dirty)

    Dir.mktmpdir("activeimpact-review-") do |review_dir|
      baseline = File.join(review_dir, "before.json")
      naive = File.join(review_dir, "first-design.json")
      summary, error, status = cli("snapshot", "--json", "--summary", "--save", baseline)
      expect(status).to be_success, error
      expect(JSON.parse(summary)).to include("view" => "summary", "complete" => true)
      expect(JSON.parse(summary).dig("provenance", "revision")).to eq(base)
      expect(JSON.parse(summary).dig("provenance", "state")).to eq("dirty")
      expect(JSON.parse(File.read(baseline))).to include("snapshot_kind" => "complete_architecture")
      behavior_specs
      legacy_path = File.join(@root, "app/models/legacy_order.rb")
      File.write(legacy_path, File.read(legacy_path) + "# keep old debt\n")
      expect(File.read(initially_dirty)).to eq(initial_contents)
      write("app/models/pricing_rule.rb", "class PricingRule; def self.apply(amount); amount * 1.2; end; end\n")
      write("spec/models/pricing_rule_spec.rb", <<~SOURCE)
        require_relative "../../app/models/pricing_rule"
        RSpec.describe PricingRule do
          it { expect(described_class.apply(100)).to be_within(0.001).of(120) }
        end
      SOURCE
      write("spec/services/order_submission_spec.rb", <<~SOURCE)
        require_relative "../../app/services/order_submission"
        RSpec.describe OrderSubmission do
          it { expect(described_class.call(100)).to be_within(0.001).of(120) }
        end
      SOURCE
      write("app/controllers/checkout_controller.rb", <<~SOURCE)
        require_relative "../models/pricing_rule"
        class CheckoutController
          def create(amount)
            PricingRule.apply(amount)
          end
        end
      SOURCE
      write("spec/controllers/checkout_controller_spec.rb", <<~SOURCE)
        require_relative "../../app/controllers/checkout_controller"
        RSpec.describe CheckoutController do
          it { expect(described_class.new.create(100)).to eq(120) }
        end
      SOURCE
      behavior_specs

      first_design = comparison(baseline)
      expect(first_design.fetch("relationships").fetch("added")).to include(
        hash_including("from" => "app/controllers", "to" => "app/models", "current_example" => "app/controllers/checkout_controller.rb")
      )
      _output, error, status = cli("snapshot", "--save", naive)
      expect(status).to be_success, error

      inspection, error, status = cli("inspect", "app/services/order_submission.rb", "--json")
      expect(status).to be_success, error
      owner = JSON.parse(inspection)
      expect(owner.fetch("incoming_production_callers").keys).to eq(["app/controllers/orders_controller.rb"])
      expect(owner.fetch("outgoing_dependencies").keys).to eq(["app/models/pricing_rule.rb"])
      expect(owner.fetch("incoming_test_references").keys).to include("spec/services/order_submission_spec.rb")
      summary, error, status = cli("inspect", "app/services/order_submission.rb", "--json", "--summary")
      expect(status).to be_success, error
      expect(JSON.parse(summary).dig("outgoing_dependencies", "examples", 0, "path")).to eq("app/models/pricing_rule.rb")
      summary, error, status = cli("plan", "--base", base, "--json", "--summary")
      expect(status).to be_success, error
      full_plan, error, status = cli("plan", "--base", base, "--json")
      expect(status).to be_success, error
      full_plan = JSON.parse(full_plan)
      compact_plan = JSON.parse(summary)
      expect(compact_plan).to include(full_plan.slice("base", "command", "recommendation", "selected_count",
        "changed_count", "eligible_spec_count", "direct_count", "additional_count"))
      expect(compact_plan.dig("targets", "total")).to eq(full_plan.fetch("targets").size)
      expect(full_plan.fetch("unsupported")).to include("README.md")
      expect(cli("check-size", "--base", base).last).to be_success

      impact, error, status = cli("impact", "--base", base, "--explain", "--json")
      expect(status).to be_success, error
      selection = JSON.parse(impact)
      expect(selection.fetch("direct_targets")).to include("spec/services/order_submission_spec.rb")
      expect(selection.fetch("additional_targets")).to include("spec/controllers/orders_controller_spec.rb")
      expect(selection.fetch("predecessors").fetch("app/services/order_submission.rb")).to include(
        "target" => "app/models/pricing_rule.rb"
      )
      summary, error, status = cli("impact", "--base", base, "--explain", "--json", "--summary")
      expect(status).to be_success, error
      compact = JSON.parse(summary)
      expect(compact).to include(selection.slice("base", "recommendation", "selected_count", "eligible_spec_count",
        "direct_count", "additional_count", "fallback_count", "overlap_count", "affected_count", "warning_count"))
      expect(compact.dig("targets", "total")).to eq(selection.fetch("targets").size)
      expect(compact.dig("targets", "examples").map { |row| row.fetch("selection") }).to include("direct", "additional")
      expect(cli("verify", "--base", base, "--impact").last).to be_success
      expect(File.read(initially_dirty)).to eq(initial_contents)

      write("app/controllers/checkout_controller.rb", <<~SOURCE)
        require_relative "../services/order_submission"
        class CheckoutController
          def create(amount)
            OrderSubmission.call(amount)
          end
        end
      SOURCE
      behavior_specs

      improved = comparison(baseline)
      expect(improved.fetch("relationships").fetch("added")).to be_empty
      expect(improved.fetch("groups").fetch("app/controllers").fetch("metrics").fetch("ruby_lines").fetch("delta")).to be > 0
      revised = comparison(naive)
      summary, error, status = cli("snapshot", "--compare", naive, "--json", "--summary")
      expect(status).to be_success, error
      expect(JSON.parse(summary).dig("comparison", "relationships", "removed", "examples")).to eq(revised.dig("relationships", "removed"))
      expect(revised.fetch("relationships").fetch("removed")).to include(
        hash_including("from" => "app/controllers", "to" => "app/models", "evidence" => "static")
      )
      expect(JSON.parse(File.read(baseline)).fetch("relationships")).not_to include(
        hash_including("from" => "app/controllers", "to" => "app/models")
      )
      expect(JSON.parse(File.read(baseline)).fetch("relationships")).to include(
        hash_including("from" => "app/services", "to" => "app/models")
      )
      expect(cli("verify", "--base", base, "--impact").last).to be_success
    end
  end

  it "selects direct and indirect targets in a plain Ruby library" do
    git("init", "--quiet", "-b", "main")
    git("config", "user.name", "Fixture")
    git("config", "user.email", "fixture@example.test")
    write("lib/pricing/calculator.rb", <<~SOURCE)
      module Pricing
        class Calculator
          def self.total(amount)
            amount + 10
          end
        end
      end
    SOURCE
    write("lib/pricing/statement.rb", <<~SOURCE)
      require_relative "calculator"
      module Pricing
        class Statement
          def self.total(amount)
            Calculator.total(amount)
          end
        end
      end
    SOURCE
    write("spec/pricing/calculator_spec.rb", <<~SOURCE)
      require_relative "../../lib/pricing/calculator"
      RSpec.describe Pricing::Calculator do
        it { expect(described_class.total(100)).to eq(110) }
      end
    SOURCE
    write("spec/pricing/statement_spec.rb", <<~SOURCE)
      require_relative "../../lib/pricing/statement"
      RSpec.describe Pricing::Statement do
        it { expect(described_class.total(100)).to eq(110) }
      end
    SOURCE
    base = commit
    write("lib/pricing/calculator.rb", <<~SOURCE)
      module Pricing
        class Calculator
          def self.total(amount)
            10 + amount
          end
        end
      end
    SOURCE

    full, error, status = cli("impact", "--base", base, "--explain", "--json")
    expect(status).to be_success, error
    selection = JSON.parse(full)
    expect(selection.fetch("direct_targets")).to include("spec/pricing/calculator_spec.rb")
    expect(selection.fetch("additional_targets")).to include("spec/pricing/statement_spec.rb")
    summary, error, status = cli("impact", "--base", base, "--explain", "--json", "--summary")
    expect(status).to be_success, error
    expect(JSON.parse(summary)).to include(selection.slice("base", "recommendation", "selected_count", "eligible_spec_count"))
    expect(cli("verify", "--base", base, "--impact").last).to be_success
  end
end
