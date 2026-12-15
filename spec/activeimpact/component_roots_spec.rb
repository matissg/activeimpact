# frozen_string_literal: true

require "json"
require_relative "../support/repository"

RSpec.describe "Component roots" do
  include_context "a Git project"

  before do
    fixture = File.expand_path("../../benchmark/fixtures/components", __dir__)
    FileUtils.cp_r("#{fixture}/.", @root)
    @base = commit
  end

  it "maps a direct service change to its component spec" do
    write("components/orders/app/services/total.rb", <<~SOURCE)
      require_relative "../models/price_snapshot"

      class Total
        def self.value
          3 * PriceSnapshot.value
        end
      end
    SOURCE

    result = impact

    expect(result.fetch("targets")).to eq(["components/orders/spec/services/total_spec.rb"])
    expect(result.fetch("eligible_spec_count")).to eq(3)
    expect(result.fetch("unsupported")).to be_empty
  end

  it "selects a nested Rails spec but preserves its independent bundle warning" do
    %w[app components spec].each { |path| FileUtils.rm_r(File.join(@root, path)) }
    model = "store/app/models/quote.rb"
    target = "store/spec/models/quote_spec.rb"
    write("store/Gemfile")
    write("store/config/application.rb")
    write(model, "class Quote; end\n")
    write(target, "RSpec.describe Quote do; end\n")
    @base = commit
    write(model, "class Quote; CURRENCY = :usd; end\n")

    {"plan" => [], "impact" => ["--explain"]}.each do |command, options|
      output, error, status = cli(command, "--base", "HEAD", "--json", *options)
      report = JSON.parse(output)

      expect(status).to be_success, error
      expect(report.fetch("targets")).to eq([target])
      expect(report.fetch("eligible_spec_count")).to eq(1)
      expect(report.fetch("project_roots")).to include("store")
      expect(report.fetch("layout_omissions")).to be_empty
      expect(report.fetch("unsupported")).to be_empty
      expect(report.fetch("unassessed_paths")).to be_empty
      expect(report.dig("recommendation", "action")).to eq("full_suite")
      expect(report.dig("recommendation", "reason_codes")).to include("shared_setup")
      expect(report.dig("verification_scope", "limitations").join(" "))
        .to include("independent project roots require their own verified bundle and setup")
    end
  end

  it "maps component views with the owner's request conventions" do
    view = "components/orders/app/views/orders/show.html.erb"
    target = "components/orders/spec/requests/orders_spec.rb"
    write(view, "<h1>Orders</h1>\n")
    write(target, "RSpec.describe OrdersController do; end\n")
    @base = commit
    write(view, "<h1>Recent orders</h1>\n")

    expect(impact.fetch("targets")).to eq([target])
  end

  it "executes a component spec path with spaces and non-ASCII characters" do
    source = "components/orders/app/services/café report.rb"
    target = "components/orders/spec/services/café report_spec.rb"
    write(source, "module CafeReport; end\n")
    write(target, 'RSpec.describe("café report") { it { expect(true).to be(true) } }' + "\n")
    @base = commit
    write(source, "module CafeReport; VALUE = true; end\n")

    output, error, status = cli("verify", "--base", @base)

    expect(status).to be_success, output + error
    expect(output).to include("1 example, 0 failures", target)
  end

  it "follows a shared model through cross-component callers and leaves an unrelated package out" do
    write("app/models/price.rb", <<~SOURCE)
      class Price
        def self.value
          2
        end
      end
    SOURCE

    result = impact

    expect(result.fetch("targets")).to contain_exactly(
      "spec/models/price_spec.rb", "components/orders/spec/services/total_spec.rb"
    )
    expect(result.fetch("eligible_spec_count")).to eq(3)
    expect(result.fetch("affected")).to include(
      "components/orders/app/models/price_snapshot.rb", "components/orders/app/services/total.rb"
    )
    expect(result.fetch("targets")).not_to include("components/catalog/spec/services/shipping_quote_spec.rb")
  end

  it "counts a mapped caller spec for a changed dependency without its own spec" do
    write("lib/discounts/promo.rb", "module Discounts; class Promo; def self.value; 1; end; end; end\n")
    write("lib/commerce/fee_checkout.rb", <<~SOURCE)
      require_relative "../discounts/promo"
      module Commerce
        class FeeCheckout
          def self.value
            Discounts::Promo.value
          end
        end
      end
    SOURCE
    write("spec/lib/commerce/fee_checkout_spec.rb", <<~SPEC)
      require_relative "../../../lib/commerce/fee_checkout"
      RSpec.describe Commerce::FeeCheckout do
        it { expect(described_class.value).to eq(1) }
      end
    SPEC
    @base = commit
    write("lib/discounts/promo.rb", "module Discounts; class Promo; def self.value; 2; end; end; end\n")
    write("lib/commerce/fee_checkout.rb", File.read(File.join(@root, "lib/commerce/fee_checkout.rb")) + "# changed\n")

    result = impact

    expect(result.fetch("targets")).to eq(["spec/lib/commerce/fee_checkout_spec.rb"])
    expect(result.fetch("unmapped")).to be_empty
    expect(result.fetch("recommendation").fetch("action")).to eq("selected_targets")
  end

  it "reports duplicate component constants instead of guessing an owner" do
    write("components/catalog/app/models/price.rb", <<~SOURCE)
      class Price
        def self.value
          100
        end
      end
    SOURCE
    write("components/catalog/app/services/shipping_quote.rb", <<~SOURCE)
      class ShippingQuote
        def self.value
          Price.value
        end
      end
    SOURCE
    @base = commit
    write("app/models/price.rb", "class Price\n  def self.value\n    2\n  end\nend\n")

    result = impact

    expect(result.fetch("warning_details").map { |warning| warning.fetch("kind") }).to include("ambiguous_reference")
    expect(result.fetch("complete")).to be(false)
    expect(result.dig("recommendation", "reason_codes")).to include("analysis_incomplete")
    expect(result.fetch("targets")).not_to include("components/catalog/spec/services/shipping_quote_spec.rb")
  end

  it "keeps unrelated duplicate constants from blocking a clean focused change" do
    write("components/catalog/app/models/price.rb", "class Price; VALUE = 100; end\n")
    write("components/catalog/app/services/shipping_quote.rb", "class ShippingQuote; def self.value; Price::VALUE; end; end\n")
    write("lib/selector.rb", "class Selector; end\n")
    write("spec/lib/selector_spec.rb", "RSpec.describe Selector do; end\n")
    @base = commit
    write("lib/selector.rb", "class Selector; VALUE = true; end\n")

    result = impact

    expect(result.fetch("complete")).to be(true)
    expect(result.fetch("warning_details").map { |warning| warning.fetch("kind") }).not_to include("ambiguous_reference")
    expect(result.fetch("targets")).to eq(["spec/lib/selector_spec.rb"])
  end

  it "keeps a removed package in scope diagnostics" do
    FileUtils.rm_r(File.join(@root, "components/orders"))

    result = impact

    expect(result.fetch("layout_omissions").join).to include("components/orders")
    expect(result.fetch("recommendation").fetch("action")).to eq("manual_review")
    expect(result.fetch("complete")).to be(false)
  end

  it "keeps documentation changes out of a focused code selection" do
    write("README.md", "release notes\n")
    write("app/models/price.rb", "class Price\n  def self.value\n    2\n  end\nend\n")

    result = impact

    expect(result.fetch("targets")).to contain_exactly(
      "spec/models/price_spec.rb", "components/orders/spec/services/total_spec.rb"
    )
    expect(result.fetch("recommendation").fetch("reason_codes")).not_to include("layout_incomplete")
  end

  it "runs the root and component specs and rejects failed evidence" do
    receipt = File.join(File.dirname(@root), "activeimpact-#{File.basename(@root)}.json")
    write("app/models/price.rb", "class Price\n  def self.value\n    2\n  end\nend\n")

    output, error, status = cli("verify", "--base", @base, "--impact", "--receipt", receipt)
    expect(status.exitstatus).to eq(1), output + error
    expect(output).to include("2 examples, 1 failure")
    expect(output).to include("components/orders/spec/services/total_spec.rb")

    output, error, status = cli("evidence", "--base", @base, "--impact", "--receipt", receipt, "--json")
    report = JSON.parse(output)
    expect(status.exitstatus).to eq(3), error
    expect(report.fetch("status")).to eq("rejected")
    expect(report.dig("evidence", "receipt", "reason")).to eq("receipt_not_passing")

    write("app/models/price.rb", "# Price value remains explicit.\nclass Price\n  def self.value\n    1\n  end\nend\n")
    passing_receipt = "#{receipt}.passing"
    output, error, status = cli("verify", "--base", @base, "--impact", "--receipt", passing_receipt)
    expect(status.exitstatus).to eq(0), output + error
    expect(output).to include("2 examples, 0 failures")
    output, error, status = cli("evidence", "--base", @base, "--impact", "--receipt", passing_receipt, "--json")
    expect(status.exitstatus).to eq(0), error
    expect(JSON.parse(output).fetch("status")).to eq("satisfied")
  ensure
    FileUtils.rm_f(receipt)
    FileUtils.rm_f("#{receipt}.passing")
  end

  it "rejects a passing receipt after a same-size edit to an unchanged component caller" do
    receipt = File.join(File.dirname(@root), "activeimpact-#{File.basename(@root)}.json")
    write("app/models/price.rb", "# unchanged result\nclass Price\n  def self.value\n    1\n  end\nend\n")
    @base = commit
    write("app/models/price.rb", "# changed result\nclass Price\n  def self.value\n    1\n  end\nend\n")

    output, error, status = cli("verify", "--base", @base, "--impact", "--receipt", receipt)
    expect(status).to be_success, output + error

    caller = File.join(@root, "components/orders/app/models/price_snapshot.rb")
    File.write(caller, File.read(caller).sub("Price.value", "Price.total"))
    output, error, status = cli("evidence", "--base", @base, "--impact", "--receipt", receipt, "--json")
    report = JSON.parse(output)

    expect(status.exitstatus).to eq(3), error
    expect(report.fetch("status")).to eq("rejected")
    expect(report.fetch("reason_codes")).to include("stale_receipt")
  ensure
    FileUtils.rm_f(receipt)
  end

  it "keeps passing tests insufficient while a relevant component reference is ambiguous" do
    receipt = File.join(File.dirname(@root), "activeimpact-#{File.basename(@root)}.ambiguous.json")
    write("components/catalog/app/models/price.rb", "class Price; VALUE = 100; end\n")
    write("components/catalog/app/services/shipping_quote.rb", "class ShippingQuote; def self.value; Price::VALUE; end; end\n")
    @base = commit
    write("app/models/price.rb", "# reviewed scope\nclass Price\n  def self.value\n    1\n  end\nend\n")

    output, error, status = cli("verify", "--base", @base, "--impact", "--receipt", receipt)
    expect(status).to be_success, output + error
    output, error, status = cli("evidence", "--base", @base, "--impact", "--receipt", receipt, "--json")
    report = JSON.parse(output)

    expect(status.exitstatus).to eq(2), error
    expect(report.fetch("status")).to eq("review_required")
    expect(report.fetch("reason_codes")).to include("analysis_incomplete")
    expect(report.dig("recommendation", "action")).to eq("manual_review")
  ensure
    FileUtils.rm_f(receipt)
  end

  it "uses validated project roots for a nonstandard package path" do
    write(".activeimpact.yml", "version: 1\nproject_roots:\n  - modules/orders\n")
    write("modules/orders/app/services/charge.rb", "class Charge; end\n")
    write("modules/orders/spec/services/charge_spec.rb", "RSpec.describe Charge do; end\n")
    @base = commit
    write("modules/orders/app/services/charge.rb", "class Charge\n  VALUE = 1\nend\n")

    output, error, status = cli("plan", "--base", @base, "--json")

    expect(status).to be_success, error
    expect(JSON.parse(output).fetch("targets")).to include("modules/orders/spec/services/charge_spec.rb")
  end

  it "requires manual review when a hidden component is omitted from inventory" do
    write("components/.hidden/app/models/secret.rb", "class Secret; end\n")
    write("components/.hidden/spec/models/secret_spec.rb", "RSpec.describe Secret do; end\n")
    write("app/models/price.rb", "class Price\n  def self.value\n    2\n  end\nend\n")

    output, error, status = cli("impact", "--base", @base, "--json")
    report = JSON.parse(output)

    expect(status).to be_success, error
    expect(report.fetch("complete")).to be(false)
    expect(report.dig("layout", "omissions").join(" ")).to include("components/.hidden")
    expect(report.fetch("recommendation").fetch("action")).to eq("manual_review")
    expect(report.fetch("targets")).not_to include("components/.hidden/spec/models/secret_spec.rb")
  end

  it "requires manual review for changed unsupported Ruby executables" do
    write("script/maintenance.rb", "puts :maintain\n")

    output, error, status = cli("impact", "--base", @base, "--json")
    report = JSON.parse(output)

    expect(status).to be_success, error
    expect(report.fetch("unassessed_paths")).to include("script/maintenance.rb")
    expect(report.fetch("recommendation").fetch("action")).to eq("manual_review")
    expect(report.fetch("complete")).to be(false)
  end

  def impact
    output, error, status = cli("impact", "--base", @base, "--explain", "--json")
    expect(status).to be_success, error
    JSON.parse(output)
  end
end
