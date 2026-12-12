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
    write("app/models/pricing_rule.rb", "class PricingRule; def self.apply(amount); amount * 1.1; end; end\n")
    write("app/services/order_submission.rb", <<~SOURCE)
      require_relative "../models/pricing_rule"
      class OrderSubmission
        def self.call(amount)
          PricingRule.apply(amount)
        end
      end
    SOURCE
    write("app/controllers/orders_controller.rb", <<~SOURCE)
      require_relative "../services/order_submission"
      class OrdersController
        def create(amount)
          OrderSubmission.call(amount)
        end
      end
    SOURCE
    write("spec/models/pricing_rule_spec.rb", <<~SOURCE)
      require_relative "../../app/models/pricing_rule"
      RSpec.describe PricingRule do
        it { expect(described_class.apply(100)).to be_within(0.001).of(110) }
      end
    SOURCE
    write("spec/services/order_submission_spec.rb", <<~SOURCE)
      require_relative "../../app/services/order_submission"
      RSpec.describe OrderSubmission do
        it { expect(described_class.call(100)).to be_within(0.001).of(110) }
      end
    SOURCE
    write("spec/controllers/orders_controller_spec.rb", <<~SOURCE)
      require_relative "../../app/controllers/orders_controller"
      RSpec.describe OrdersController do
        it { expect(described_class.new.create(100)).to eq(OrderSubmission.call(100)) }
      end
    SOURCE
    base = commit

    Dir.mktmpdir("activeimpact-review-") do |review_dir|
      baseline = File.join(review_dir, "before.json")
      naive = File.join(review_dir, "first-design.json")
      summary, error, status = cli("snapshot", "--json", "--summary", "--save", baseline)
      expect(status).to be_success, error
      expect(JSON.parse(summary)).to include("view" => "summary", "complete" => true)
      expect(JSON.parse(File.read(baseline))).to include("snapshot_kind" => "complete_architecture")
      behavior_specs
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
      expect(JSON.parse(summary)).to include("base" => base, "command" => "plan")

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
      expect(compact).to include(selection.slice("base", "recommendation", "selected_count", "direct_count", "additional_count"))
      expect(compact.dig("targets", "examples").map { |row| row.fetch("selection") }).to include("direct", "additional")
      expect(cli("verify", "--base", base, "--impact").last).to be_success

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
end
