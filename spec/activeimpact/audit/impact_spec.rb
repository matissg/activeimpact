# frozen_string_literal: true

require "json"
require_relative "../../support/repository"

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
    expect(result.fetch("edges")).to include(hash_including("source" => "app/interactions/reports/build.rb",
      "target" => "app/services/helper.rb", "historical" => true))
  end

  it "links changed names to callers at either revision and merges direct and inferred targets" do
    write("lib/client.rb", "class OldClient; end")
    write("spec/legacy_spec.rb", '"OldClient".constantize')
    write("spec/current_spec.rb", "Client.new")
    write("spec/client_spec.rb", "")
    commit
    write("lib/client.rb", "class Client; end")
    result = impact
    expect(result.fetch("targets")).to eq(%w[spec/client_spec.rb spec/current_spec.rb spec/legacy_spec.rb])
    expect(result.fetch("predecessors")).to include(
      "spec/legacy_spec.rb" => hash_including("historical" => true),
      "spec/current_spec.rb" => hash_including("historical" => false)
    )
    expect(result.fetch("edges")).to include(hash_including("detail" => "OldClient", "kind" => "dynamic", "historical" => true))
    legacy = impact("--explain", "--summary").dig("targets", "examples").find { |row| row.fetch("target") == "spec/legacy_spec.rb" }
    expect(legacy.dig("caller_path", "links", "examples").first).to include("historical" => true, "kind" => "dynamic")
    %w[text markdown].each do |format|
      output, error, status = cli("impact", "--explain", "--format", format)
      expect(status).to be_success, error
      expect(output).to include("OldClient", "historical", "dynamic", "caller spec")
    end
  end

  it "reindexes same-length edits and removed sources on each invocation" do
    write("lib/item.rb", "class OldItem; end\n")
    write("spec/old_item_spec.rb", "OldItem.new\n")
    write("spec/new_item_spec.rb", "NewItem.new\n")
    write("spec/alt_item_spec.rb", "AltItem.new\n")
    base = commit
    write("lib/item.rb", "class NewItem; end\n")
    expect(impact("--base", base).fetch("targets")).to contain_exactly("spec/new_item_spec.rb", "spec/old_item_spec.rb")
    write("lib/item.rb", "class AltItem; end\n")
    expect(impact("--base", base).fetch("targets")).to contain_exactly("spec/alt_item_spec.rb", "spec/old_item_spec.rb")
    File.delete(File.join(@root, "lib/item.rb"))
    expect(impact("--base", base).fetch("targets")).to eq(["spec/old_item_spec.rb"])
  end

  it "tracks each namespaced owner independently across a move" do
    write("lib/first.rb", "module Shipping; class Client; end; end\n")
    write("lib/second.rb", "class Shipping::Client; end\n")
    write("spec/client_calls_spec.rb", "module Shipping; Client.new; end\n")
    commit
    git("mv", "lib/first.rb", "lib/moved.rb")
    write("lib/second.rb", "class Shipping::Client; end # revised\n")
    result = impact
    owners = result.fetch("edges").select { |edge| edge["source"] == "spec/client_calls_spec.rb" }
    expect(owners.map { |edge| edge.values_at("target", "historical") }).to contain_exactly(
      ["lib/first.rb", true], ["lib/moved.rb", false], ["lib/second.rb", false]
    )
    expect(result.dig("predecessors", "spec/client_calls_spec.rb")).to include("target" => "lib/first.rb", "historical" => true)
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

  it "follows an included lexical constant without selecting its absolute counterpart" do
    write("lib/global.rb", "class Policy; LIMIT = 7; end\n")
    write("lib/defaults.rb", "module Local; module Defaults; LIMIT = 9; end; end\n")
    write("lib/local_policy.rb", "module Local; class Policy; include Defaults; end; end\n")
    write("lib/reader.rb", "module Local; class Reader; def self.limit = Policy::LIMIT; end; end\n")
    write("lib/absolute.rb", "module Local; class Absolute; def self.limit = ::Policy::LIMIT; end; end\n")
    write("spec/lib/defaults_spec.rb", "Local::Defaults::LIMIT\n")
    write("spec/lib/local_policy_spec.rb", "Local::Policy\n")
    write("spec/lib/reader_spec.rb", "Local::Reader.limit\n")
    write("spec/lib/absolute_spec.rb", "Local::Absolute.limit\n")
    base = commit
    write("lib/defaults.rb", "module Local; module Defaults; LIMIT = 10; end; end\n")

    result = impact("--base", base)

    expect(result.fetch("targets")).to contain_exactly(
      "spec/lib/defaults_spec.rb", "spec/lib/local_policy_spec.rb", "spec/lib/reader_spec.rb"
    )
    expect(result.fetch("complete")).to be(true)
    expect(result.fetch("edges")).to include(hash_including(
      "source" => "lib/reader.rb", "target" => "lib/defaults.rb", "kind" => "constant", "detail" => "Policy::LIMIT"
    ))

    base = commit
    write("lib/global.rb", "class Policy; LIMIT = 8; end\n")
    absolute_result = impact("--base", base)
    expect(absolute_result.fetch("targets")).to include("spec/lib/absolute_spec.rb")
    expect(absolute_result.fetch("complete")).to be(true)

    base = commit
    write("lib/local_policy.rb", "module Local; class Policy; include Defaults; VERSION = 2; end; end\n")
    policy_result = impact("--base", base)
    expect(policy_result.fetch("targets")).to include("spec/lib/reader_spec.rb")
    expect(policy_result.fetch("targets")).not_to include("spec/lib/absolute_spec.rb")
    expect(policy_result.fetch("complete")).to be(true)
  end

  it "resolves a nested include within the shadowing namespace and follows changes to its owner" do
    settings = "class Local::Policy::Settings; include ::Local::Defaults; end\n"
    write("lib/global.rb", "class Policy; LIMIT = 7; class Settings; LIMIT = 8; end; end\n")
    write("lib/local/policy.rb", "module Local; class Policy; end; end\n")
    write("lib/local/policy/settings.rb", settings)
    write("lib/defaults.rb", "module Local; module Defaults; LIMIT = 9; end; end\n")
    write("lib/use_limit.rb", "module Local; class Reader; def self.limit = Policy::Settings::LIMIT; end; end\n")
    write("spec/lib/defaults_spec.rb", "Local::Defaults::LIMIT\n")
    write("spec/lib/reader_spec.rb", "Local::Reader.limit\n")
    write("spec/lib/absolute_spec.rb", "::Policy::Settings::LIMIT\n")
    base = commit
    write("lib/defaults.rb", "module Local; module Defaults; LIMIT = 10; end; end\n")

    result = impact("--base", base)

    expect(result).to include("targets" => %w[spec/lib/defaults_spec.rb spec/lib/reader_spec.rb],
      "complete" => true, "warnings" => [], "fallback_causes" => [],
      "recommendation" => {"action" => "selected_targets", "reason_codes" => []})
    reader_edges = result.fetch("edges").select { |edge| edge["source"] == "lib/use_limit.rb" }
    expect(reader_edges.map { |edge| edge.values_at("target", "detail") }).to contain_exactly(
      ["lib/local/policy/settings.rb", "Policy::Settings::LIMIT"], ["lib/defaults.rb", "Policy::Settings::LIMIT"]
    )

    base = commit
    write("lib/local/policy/settings.rb", settings.sub("Defaults;", "Defaults; VERSION = 2;"))
    result = impact("--base", base)
    expect(result).to include("targets" => ["spec/lib/reader_spec.rb"], "complete" => true,
      "warnings" => [], "fallback_causes" => [])

    write("lib/override.rb", "class Local::Policy::Settings; LIMIT = 11; end\n")
    base = commit
    write("lib/defaults.rb", "module Local; module Defaults; LIMIT = 12; end; end\n")
    expect(impact("--base", base).fetch("targets")).to eq(["spec/lib/defaults_spec.rb"])
  end

  ["::Local::Defaults", "Defaults"].each do |mixin|
    it "resolves a descendant of the namespace-only mixin #{mixin}" do
      defaults = "module Local; module Defaults; class Settings; LIMIT = 9; end; end; end\n"
      policy = "module Local; class Policy; include #{mixin}; end; end\n"
      write("lib/defaults.rb", defaults)
      write("lib/local/policy.rb", policy)
      write("lib/global.rb", "module Defaults; class Settings; LIMIT = 8; end; end; class Policy; LIMIT = 7; end\n")
      write("lib/use_limit.rb", <<~RUBY)
        module Local
          class Reader
            module Defaults
              class Settings; LIMIT = 6; end
            end
            def self.limit = Policy::Settings::LIMIT
          end
        end
      RUBY
      write("spec/lib/defaults_spec.rb", "Local::Defaults::Settings::LIMIT\n")
      write("spec/lib/reader_spec.rb", "Local::Reader.limit\n")
      write("spec/lib/absolute_spec.rb", "::Policy::LIMIT\n")
      base = commit
      write("lib/defaults.rb", defaults.sub("= 9", "= 10"))

      result = impact("--base", base)

      expect(result).to include("targets" => %w[spec/lib/defaults_spec.rb spec/lib/reader_spec.rb],
        "complete" => true, "warnings" => [], "fallback_causes" => [],
        "recommendation" => {"action" => "selected_targets", "reason_codes" => []})
      edges = result.fetch("edges").select { |edge| edge["source"] == "lib/use_limit.rb" }
      expect(edges.map { |edge| edge.values_at("target", "detail") }).to eq([["lib/defaults.rb", "Policy::Settings::LIMIT"]])

      base = commit
      write("lib/local/policy.rb", policy.sub("#{mixin};", "#{mixin}; VERSION = 2;"))
      result = impact("--base", base)
      expect(result).to include("targets" => ["spec/lib/reader_spec.rb"],
        "complete" => true, "warnings" => [], "fallback_causes" => [])
      expect(result.fetch("edges")).to include(hash_including("source" => "lib/use_limit.rb",
        "target" => "lib/local/policy.rb", "detail" => "Policy::Settings::LIMIT"))

      write("lib/override.rb", "class Local::Policy; class Settings; LIMIT = 11; end; end\n")
      base = commit
      write("lib/defaults.rb", defaults.sub("= 9", "= 12"))
      expect(impact("--base", base).fetch("targets")).to eq(["spec/lib/defaults_spec.rb"])
    end
  end

  it "selects an implicit included constant ahead of a top-level constant" do
    presets = "module Shipping; module Presets; class Rate; VALUE = 9; end; end; end\n"
    write("lib/presets.rb", presets)
    write("lib/global.rb", "class Rate; VALUE = 7; end\n")
    write("lib/price.rb", "module Shipping; class Price; include Presets; def self.rate = Rate::VALUE; end; end\n")
    write("lib/local.rb", "module Shipping; class Local; include Presets; class Rate; VALUE = 8; end; def self.rate = Rate::VALUE; end; end\n")
    write("lib/global_reader.rb", "module Shipping; class GlobalReader; include Presets; def self.rate = ::Rate::VALUE; end; end\n")
    write("lib/singleton_reader.rb", <<~RUBY)
      module Shipping
        class SingletonReader
          include Presets
          class << self
            def rate = Rate::VALUE
          end
        end
      end
    RUBY
    write("spec/spec_helper.rb", %w[presets global price local global_reader singleton_reader].map { |name| "require_relative '../lib/#{name}'\n" }.join)
    write(".rspec", "--require spec_helper\n")
    write("spec/lib/presets_spec.rb", "RSpec.describe Shipping::Presets::Rate do; it { expect(described_class::VALUE).to be_positive }; end")
    write("spec/lib/global_spec.rb", "RSpec.describe Rate do; it { expect(described_class::VALUE).to be_positive }; end")
    {"price" => ["Price", 9], "local" => ["Local", 8], "global_reader" => ["GlobalReader", 7],
     "singleton_reader" => ["SingletonReader", 7]}.each do |path, (name, rate)|
      write("spec/lib/#{path}_spec.rb", "RSpec.describe Shipping::#{name} do; it { expect(described_class.rate).to eq(#{rate}) }; end")
    end
    base = commit
    write("lib/presets.rb", presets.sub("= 9", "= 10"))

    result = impact("--base", base, "--explain")
    expect(result).to include("complete" => true, "warnings" => [],
      "targets" => %w[spec/lib/presets_spec.rb spec/lib/price_spec.rb])
    expect(result.dig("predecessors", "lib/price.rb")).to include(
      "target" => "lib/presets.rb", "kind" => "constant", "detail" => "Rate::VALUE"
    )
    output, error, status = cli("plan", "--base", base, "--json")
    expect(status).to be_success, error
    expect(JSON.parse(output).fetch("targets")).to eq(["spec/lib/presets_spec.rb"])

    rspec = [RbConfig.ruby, Gem.bin_path("rspec-core", "rspec"), "--format", "json"]
    output, error, status = Open3.capture3(*rspec, chdir: @root)
    expect(status.exitstatus).to eq(1), error
    examples = JSON.parse(output).fetch("examples")
    expect(examples.map { |row| row.values_at("file_path", "status") }).to contain_exactly(
      ["./spec/lib/presets_spec.rb", "passed"], ["./spec/lib/price_spec.rb", "failed"],
      ["./spec/lib/local_spec.rb", "passed"], ["./spec/lib/global_reader_spec.rb", "passed"],
      ["./spec/lib/singleton_reader_spec.rb", "passed"], ["./spec/lib/global_spec.rb", "passed"]
    )

    write("lib/presets.rb", presets)
    write("lib/global.rb", "class Rate; VALUE = 10; end\n")
    expect(impact("--base", base)).to include("complete" => true, "warnings" => [],
      "targets" => %w[spec/lib/global_reader_spec.rb spec/lib/global_spec.rb spec/lib/singleton_reader_spec.rb])
  end

  guarded_reopening = "if ENV['PRICE_PRESETS'] == 'yes'; class Price; include Presets; end; end"
  {
    before: ["CAPTURED = Rate::VALUE; include Presets; def self.rate = CAPTURED", "global"],
    after: ["include Presets; CAPTURED = Rate::VALUE; def self.rate = CAPTURED", "presets"],
    deferred: ["def self.rate = Rate::VALUE; include Presets", "presets"],
    early_invocation: ["def self.read_rate = Rate::VALUE; CAPTURED = read_rate; include Presets; def self.rate = CAPTURED", "global"],
    late_invocation: ["def self.read_rate = Rate::VALUE; include Presets; CAPTURED = read_rate; def self.rate = CAPTURED", "presets"],
    receiver: ["def Rate.rate = const_get(:VALUE); include Presets", "global"],
    argument: ["include Presets, (CAPTURED = Rate::VALUE; Module.new); def self.rate = CAPTURED", "global"],
    conditional_off: ["include Presets if ENV['PRICE_PRESETS'] == 'yes'; def self.rate = Rate::VALUE", "global", "no"],
    conditional_on: ["include Presets if ENV['PRICE_PRESETS'] == 'yes'; def self.rate = Rate::VALUE", "presets", "yes"],
    reopening_skipped: ["def self.rate = Rate::VALUE", "global", "no", :after],
    reopening_executed: ["def self.rate = Rate::VALUE", "presets", "yes", :after],
    prior_reopening_skipped: ["def self.rate = Rate::VALUE", "global", "no", :before],
    guarded_capture: ["include Presets; def self.rate = CAPTURED", "global", "yes", :capture_before],
    singleton: ["class << self; include Presets; def rate = Rate::VALUE; end", "presets"],
    enclosing: ["include Presets; class << self; def rate = Rate::VALUE; end", "global"]
  }.each do |scenario, (body, provider, condition, reopening)|
    it "selects the actual rate provider for #{scenario} lookup" do
      write("lib/global.rb", "class Rate; VALUE = #{(provider == "global") ? 9 : 5}; end\n")
      write("lib/presets.rb", "module Presets; class Rate; VALUE = #{(provider == "presets") ? 9 : 5}; end; end\n")
      source = "class Price; #{body}; end"
      source = "#{guarded_reopening}\n#{source}" if reopening == :before
      source = "if ENV['PRICE_PRESETS'] == 'yes'; class Price; CAPTURED = Rate::VALUE; end; end\n#{source}" if reopening == :capture_before
      source = "#{source}\n#{guarded_reopening}" if reopening == :after
      write("lib/price.rb", "#{source}\n")
      write("lib/unrelated.rb", "class Unrelated; VALUE = 1; end\n")
      write(".rspec", "--require spec_helper\n")
      write("spec/spec_helper.rb", %w[global presets price unrelated].map { |file| "require_relative '../lib/#{file}'\n" }.join)
      direct = "spec/lib/#{provider}_spec.rb"
      direct_owner = (provider == "global") ? "Rate" : "Presets::Rate"
      write(direct, "RSpec.describe #{direct_owner} do; it { expect(described_class::VALUE).to be_positive }; end")
      reader = (scenario == :receiver) ? "Rate" : "Price"
      write("spec/lib/price_spec.rb", "RSpec.describe #{reader} do; it { expect(described_class.rate).to eq(9) }; end")
      write("spec/lib/unrelated_spec.rb", "RSpec.describe Unrelated do; it { expect(described_class::VALUE).to be_positive }; end")
      base = commit
      ruby = [RbConfig.ruby, Gem.bin_path("rspec-core", "rspec"), "--format", "json"]
      env = {"PRICE_PRESETS" => condition}
      output, error, status = Open3.capture3(env, *ruby, chdir: @root)
      expect(status).to be_success, error + output

      file = "lib/#{provider}.rb"
      original = File.read(File.join(@root, file))
      write(file, original.sub("= 9", "= 10"))
      output, error, status = Open3.capture3(env, *ruby, chdir: @root)
      expect(status.exitstatus).to eq(1), error
      examples = JSON.parse(output).fetch("examples")
      expect(examples.map { |row| row.values_at("file_path", "status") }).to contain_exactly(
        ["./#{direct}", "passed"], ["./spec/lib/price_spec.rb", "failed"], ["./spec/lib/unrelated_spec.rb", "passed"]
      )

      result = impact("--base", base, "--explain")
      expect(result.fetch("targets")).to contain_exactly(direct, "spec/lib/price_spec.rb")
      detail = (scenario == :receiver) ? "Rate" : "Rate::VALUE"
      expect(result.dig("predecessors", "lib/price.rb")).to include("target" => file, "detail" => detail)
      if condition
        expect(result).to include("complete" => false)
        expect(result.fetch("warning_details")).to include(hash_including("path" => "lib/price.rb",
          "kind" => "unresolved_constant_prefix"))
        write(file, original)
        write("lib/unrelated.rb", "class Unrelated; VALUE = 2; end\n")
        expect(impact("--base", base)).to include("complete" => true, "warnings" => [],
          "targets" => ["spec/lib/unrelated_spec.rb"])
      else
        expect(result).to include("complete" => true, "warnings" => [])
      end
    end
  end

  {
    conditional: "include Presets if ENV['PRICE_PRESETS']; def self.rate = Rate::VALUE",
    pending: "def self.rate = Rate::VALUE; CAPTURED = rate; include Presets"
  }.each do |scenario, body|
    it "keeps an unresolved top-level prefix relevant for a #{scenario} include" do
      rate = "class BaseRate; VALUE = 9; end; class UpdatedRate; VALUE = 10; end; class Rate < BaseRate; end\n"
      write("lib/rate.rb", rate)
      write("lib/presets.rb", "module Presets; class Rate; VALUE = 5; end; end\n")
      write("lib/price.rb", "class Price; #{body}; end\n")
      write("spec/lib/rate_spec.rb", "Rate\n")
      write("spec/lib/price_spec.rb", "Price.rate\n")
      base = commit
      write("lib/rate.rb", rate.sub("Rate < BaseRate", "Rate < UpdatedRate"))

      result = impact("--base", base)
      expect(result).to include("complete" => false, "targets" => ["spec/lib/rate_spec.rb"])
      expect(result.dig("recommendation", "action")).to eq("manual_review")
      expect(result.fetch("warning_details")).to include(hash_including("path" => "lib/price.rb",
        "kind" => "unresolved_constant_prefix", "message" => a_string_including("lib/rate.rb")))
    end
  end

  it "keeps a namespace-only mixin head even when only the outer mixin has the requested descendant" do
    write("lib/defaults.rb", "module Local; module Defaults; class Other; end; end; end\n")
    write("lib/global.rb", "module Defaults; class Settings; LIMIT = 7; end; end\n")
    write("lib/policy.rb", "module Local; class Policy; include Defaults; end; end\n")
    write("lib/use_limit.rb", "module Local; class Reader; def self.limit = Policy::Settings::LIMIT; end; end\n")
    write("spec/lib/global_spec.rb", "Defaults::Settings::LIMIT\n")
    write("spec/lib/reader_spec.rb", "Local::Reader.limit\n")
    base = commit
    write("lib/global.rb", "module Defaults; class Settings; LIMIT = 8; end; end\n")

    expect(impact("--base", base)).to include("targets" => ["spec/lib/global_spec.rb"],
      "complete" => true, "warnings" => [])
  end

  it "keeps a separately declared included head relevant when its descendant is unresolved" do
    write("lib/options.rb", "module Options; end\n")
    write("lib/rate.rb", "class Options::Rate < LegacyRate; end\n")
    write("lib/price.rb", "class Price; include Options; def self.rate = Rate::VALUE; end\n")
    write("spec/lib/rate_spec.rb", "Options::Rate\n")
    base = commit
    write("lib/rate.rb", "class Options::Rate < UpdatedRate; end\n")

    result = impact("--base", base)
    expect(result).to include("complete" => false, "targets" => ["spec/lib/rate_spec.rb"])
    expect(result.dig("recommendation", "action")).to eq("manual_review")
    expect(result.fetch("warning_details")).to include(hash_including("path" => "lib/price.rb",
      "kind" => "unresolved_constant_prefix"))
  end

  it "does not bypass a namespace-only descendant that shadows the included descendant" do
    defaults = "module Local; module Defaults; class Settings; LIMIT = 9; end; end; end\n"
    write("lib/defaults.rb", defaults)
    write("lib/policy.rb", "module Local; class Policy; include Defaults; end; end\n")
    write("lib/overrides.rb", "class Local::Policy; module Settings; class Other; end; end; end\n")
    write("lib/use_limit.rb", "module Local; class Reader; def self.limit = Policy::Settings::LIMIT; end; end\n")
    write("spec/lib/defaults_spec.rb", "Local::Defaults::Settings::LIMIT\n")
    write("spec/lib/reader_spec.rb", "Local::Reader.limit\n")
    base = commit
    write("lib/defaults.rb", defaults.sub("= 9", "= 10"))

    expect(impact("--base", base)).to include("targets" => ["spec/lib/defaults_spec.rb"],
      "complete" => true, "warnings" => [])
  end

  it "prevents a passing receipt from clearing conflicting namespace-only mixins across roots" do
    defaults = "module Local; module Defaults; class Settings; LIMIT = 9; end; end; end\n"
    write("lib/defaults.rb", defaults)
    write("components/other/lib/defaults.rb", "module Local; module Defaults; class Other; end; end; end\n")
    write("lib/policy.rb", "module Local; class Policy; include ::Local::Defaults; end; end\n")
    write("lib/use_limit.rb", "module Local; class Reader; def self.limit = Policy::Settings::LIMIT; end; end\n")
    write("spec/lib/defaults_spec.rb", 'RSpec.describe("defaults") { it { expect(true).to eq(true) } }')
    write("spec/lib/reader_spec.rb", "Local::Reader.limit\n")
    base = commit
    write("lib/defaults.rb", defaults.sub("= 9", "= 10"))

    result = impact("--base", base)
    expect(result).to include("targets" => ["spec/lib/defaults_spec.rb"], "complete" => false)
    expect(result.dig("recommendation", "action")).to eq("manual_review")
    expect(result.fetch("warning_details")).to include(hash_including("path" => "lib/use_limit.rb",
      "kind" => "ambiguous_reference"))

    Dir.mktmpdir do |dir|
      options = ["--base", base, "--impact", "--receipt", File.join(dir, "run.json")]
      _, error, status = cli("verify", *options)
      expect(status).to be_success, error
      output, _, status = cli("evidence", *options, "--json")
      expect(status.exitstatus).to eq(2)
      expect(JSON.parse(output)).to include("status" => "review_required")
    end
  end

  ["include ::Local::Defaults\n    include ::Logging", "include ::Logging\n    include Defaults"].product([:explicit, :implicit]).each do |includes, lookup|
    it "escalates a changed namespace-only provider with multiple includes (#{includes.lines.first.strip}, #{lookup})" do
      defaults = "module Local; module Defaults; class Settings; LIMIT = 9; end; end; end\n"
      write("lib/defaults.rb", defaults)
      write("lib/logging.rb", "module Logging; def log_label = :policy; end\n")
      write("lib/unrelated.rb", "class Unrelated; VALUE = 1; end\n")
      if lookup == :implicit
        write("lib/reader.rb", "module Local; class Reader; #{includes}; def self.limit = Settings::LIMIT; end; end\n")
      else
        write("lib/policy.rb", "module Local; class Policy; #{includes}; end; end\n")
        write("lib/reader.rb", "module Local; class Reader; def self.limit = Policy::Settings::LIMIT; end; end\n")
      end
      write("lib/absolute.rb", "class Policy; LIMIT = 7; end; module Local; class Absolute; def self.limit = ::Policy::LIMIT; end; end\n")
      write("spec/lib/defaults_spec.rb", 'RSpec.describe Local::Defaults::Settings do; it("is positive") { expect(described_class::LIMIT).to be_positive }; end')
      write("spec/lib/reader_spec.rb", 'RSpec.describe Local::Reader do; it("reads the included limit") { expect(described_class.limit).to eq(9) }; end')
      write("spec/lib/absolute_spec.rb", 'RSpec.describe Local::Absolute do; it("reads the global limit") { expect(described_class.limit).to eq(7) }; end')
      write("spec/lib/unrelated_spec.rb", 'RSpec.describe Unrelated do; it("has a value") { expect(described_class::VALUE).to be_positive }; end')
      sources = %w[absolute logging defaults] + ((lookup == :explicit) ? ["policy"] : []) + %w[reader unrelated]
      write("spec/spec_helper.rb", sources.map { |name| "require_relative '../lib/#{name}'\n" }.join)
      write(".rspec", "--require spec_helper\n")
      base = commit
      write("lib/defaults.rb", defaults.sub("= 9", "= 10"))

      result = impact("--base", base)
      expect(result).to include("complete" => false, "targets" => ["spec/lib/defaults_spec.rb"])
      expect(result.fetch("recommendation")).to include("action" => "manual_review", "reason_codes" => include("analysis_incomplete"))
      expect(result.fetch("warning_details")).to include(hash_including("path" => "lib/reader.rb",
        "kind" => "unresolved_constant_prefix"))

      Dir.mktmpdir do |dir|
        options = ["--base", base, "--impact", "--receipt", File.join(dir, "run.json")]
        _, error, status = cli("verify", *options)
        expect(status).to be_success, error
        output, error, status = cli("evidence", *options, "--json")
        expect(status.exitstatus).to eq(2), error
        expect(JSON.parse(output)).to include("status" => "review_required")
      end

      write("lib/defaults.rb", defaults)
      write("lib/unrelated.rb", "class Unrelated; VALUE = 2; end\n")
      safe = impact("--base", base)
      expect(safe.fetch("complete")).to be(true)
      expect(safe.dig("recommendation", "action")).to eq("selected_targets")
      expect(safe.fetch("warning_details")).not_to include(hash_including("path" => "lib/reader.rb"))
      Dir.mktmpdir do |dir|
        options = ["--base", base, "--impact", "--receipt", File.join(dir, "safe.json")]
        _, error, status = cli("verify", *options)
        expect(status).to be_success, error
        output, error, status = cli("evidence", *options, "--json")
        expect(status).to be_success, error
        expect(JSON.parse(output)).to include("status" => "satisfied")
      end
    end
  end

  it "keeps an ambiguous competing include relevant without bypassing a local shadow" do
    defaults = "module Local; module Defaults; class Settings; LIMIT = 9; end; end; end\n"
    write("lib/defaults.rb", defaults)
    write("lib/competing.rb", "module Competing; class Settings; LIMIT = 8; end; end\n")
    write("lib/policy.rb", "module Local; class Policy; include ::Competing; include Defaults; end; end\n")
    write("lib/reader.rb", "module Local; class Reader; def self.limit = Policy::Settings::LIMIT; end; end\n")
    write("spec/lib/defaults_spec.rb", "Local::Defaults::Settings::LIMIT\n")
    write("spec/lib/reader_spec.rb", "Local::Reader.limit\n")
    base = commit
    write("lib/defaults.rb", defaults.sub("= 9", "= 10"))

    result = impact("--base", base)
    expect(result).to include("complete" => false, "targets" => ["spec/lib/defaults_spec.rb"])
    expect(result.fetch("warning_details")).to include(hash_including("path" => "lib/reader.rb",
      "kind" => "unresolved_constant_prefix"))

    write("lib/override.rb", "class Local::Policy; class Settings; LIMIT = 11; end; end\n")
    base = commit
    write("lib/defaults.rb", defaults.sub("= 9", "= 12"))
    result = impact("--base", base)
    expect(result).to include("complete" => true, "targets" => ["spec/lib/defaults_spec.rb"])
    expect(result.fetch("warning_details")).not_to include(hash_including("path" => "lib/reader.rb"))
  end

  it "uses the deepest indexed owner and scopes unresolved inherited references to affected paths" do
    write("lib/policy.rb", "module Local; module Policy; class Settings; end; end; end\n")
    write("lib/value.rb", "module Values; LIMIT = 9; end\n")
    write("lib/settings.rb", "class Local::Policy::Settings::Current; include ::Values; end\n")
    write("lib/base.rb", "class Base; LIMIT = 8; end\n")
    write("lib/legacy.rb", "class Local::Policy::Settings::Legacy < Base; end\n")
    write("lib/lookup.rb", "module Local; class Lookup; def self.limit = Policy::Settings::Current::LIMIT; end; end\n")
    write("lib/legacy_lookup.rb", "module Local; class LegacyLookup; def self.limit = Policy::Settings::Legacy::LIMIT; end; end\n")
    write("spec/lib/value_spec.rb", "Values::LIMIT\n")
    write("spec/lib/base_spec.rb", "Base::LIMIT\n")
    write("spec/lookup_spec.rb", "Local::Lookup.limit\n")
    write("spec/legacy_lookup_spec.rb", "Local::LegacyLookup.limit\n")
    base = commit
    write("lib/value.rb", "module Values; LIMIT = 10; end\n")

    expect(impact("--base", base)).to include("targets" => %w[spec/lib/value_spec.rb spec/lookup_spec.rb],
      "complete" => true, "warnings" => [])

    base = commit
    write("lib/base.rb", "class Base; LIMIT = 11; end\n")
    result = impact("--base", base)
    expect(result).to include("targets" => %w[spec/legacy_lookup_spec.rb spec/lib/base_spec.rb], "complete" => false,
      "recommendation" => {"action" => "manual_review", "reason_codes" => ["analysis_incomplete"]})
    expect(result.fetch("warning_details")).to contain_exactly(hash_including(
      "path" => "lib/legacy_lookup.rb", "kind" => "unresolved_constant_prefix"
    ))
  end

  it "does not assign a missing nested constant to a prefix owner and escalates the uncertainty" do
    source = "module Atlas; class Beacon; def self.status = :old; end; end\n"
    write("lib/atlas/beacon.rb", source)
    write("lib/atlas/client.rb", <<~SOURCE)
      require_relative "beacon"
      module Atlas
        class Client
          def self.status
            Beacon.status
          end
        end
      end
    SOURCE
    write("spec/lib/atlas/beacon_spec.rb", <<~SOURCE)
      require_relative "../../../lib/atlas/beacon"
      RSpec.describe Atlas::Beacon do
        it("returns the original status") { expect(described_class.status).to eq(:old) }
      end
    SOURCE
    write("spec/lib/atlas/client_spec.rb", <<~SOURCE)
      require_relative "../../../lib/atlas/client"
      RSpec.describe Atlas::Client do
        it("follows the beacon") { expect(described_class.status).to eq(:old) }
      end
    SOURCE
    write("spec/lib/atlas/missing_beacon_spec.rb", <<~SOURCE)
      module Atlas
        class Beacon; end
      end
      RSpec.describe "a missing nested constant" do
        it("remains undefined") { expect { Atlas::Beacon::Unknown }.to raise_error(NameError) }
      end
    SOURCE
    base = commit
    write("lib/atlas/beacon.rb", source.sub(":old", ":new"))

    result = impact

    expect(result.fetch("targets")).to contain_exactly(
      "spec/lib/atlas/beacon_spec.rb", "spec/lib/atlas/client_spec.rb"
    )
    expect(result.fetch("edges")).to include(hash_including(
      "source" => "lib/atlas/client.rb", "target" => "lib/atlas/beacon.rb", "kind" => "require_relative"
    ))
    expect(result.fetch("complete")).to be(false)
    expect(result.fetch("recommendation")).to include(
      "action" => "manual_review", "reason_codes" => include("analysis_incomplete")
    )
    expect(result.fetch("edges")).not_to include(hash_including(
      "source" => "spec/lib/atlas/missing_beacon_spec.rb", "target" => "lib/atlas/beacon.rb", "kind" => "constant"
    ))
    expect(result.fetch("warning_details")).to include(hash_including(
      "path" => "spec/lib/atlas/missing_beacon_spec.rb", "kind" => "unresolved_constant_prefix"
    ))

    output, error, status = cli("review", "--base", base, "--json")
    review = JSON.parse(output)
    expect(status.exitstatus).to eq(2), error
    expect(review.fetch("findings")).to include(hash_including(
      "code" => "analysis_incomplete",
      "location" => hash_including("path" => "spec/lib/atlas/missing_beacon_spec.rb")
    ))
  end

  it "explains direct and indirect specs with one shortest path through a cyclic caller graph" do
    write("config/routes.rb", "namespace :admin do\n  resources :orders\nend\n")
    controller = write("app/controllers/admin/orders_controller.rb", <<~SOURCE)
      module Admin
        class OrdersController
          def index; A.new; end
        end
      end
    SOURCE
    write("app/services/a.rb", "class A; def call; Admin::OrdersController.new; B.new; end; end\n")
    write("app/services/b.rb", "class B; def call; A.new; end; end\n")
    write("app/models/downstream.rb", "class Downstream; end\n")
    write("spec/requests/admin/orders_spec.rb", "Admin::OrdersController.new\n")
    write("spec/contracts/routes_spec.rb", "Admin::OrdersController.new\n")
    write("spec/services/a_spec.rb", "A.new\n")
    commit
    write("app/controllers/admin/orders_controller.rb", File.read(controller) + "# changed\n")

    result = impact
    evidence = result.fetch("selection_evidence")
    expect(result.fetch("direct_targets")).to eq(["spec/requests/admin/orders_spec.rb"])
    expect(result.fetch("additional_targets")).to contain_exactly("spec/contracts/routes_spec.rb", "spec/services/a_spec.rb")
    expect(evidence.fetch("spec/contracts/routes_spec.rb")).to include(
      hash_including("origin" => "reverse_dependency", "match" => "direct_spec", "source" => "spec/contracts/routes_spec.rb")
    )
    expect(evidence.fetch("spec/services/a_spec.rb")).to include(
      hash_including("origin" => "reverse_dependency", "match" => "exact", "source" => "app/services/a.rb")
    )
    predecessors = result.fetch("predecessors")
    expect(predecessors.fetch("app/services/b.rb")).to include("target" => "app/services/a.rb")
    expect(predecessors.fetch("app/services/a.rb")).to include("target" => "app/controllers/admin/orders_controller.rb")
    expect(result.fetch("affected")).not_to include("app/models/downstream.rb")

    output, error, status = cli("impact", "--explain")
    expect(status).to be_success, error
    expect(output).to include("additional target", "caller spec", "spec/contracts/routes_spec.rb", "spec/contracts/routes_spec.rb:1")
    expect(output).not_to include("changed spec")
    expect(output).to include("direct target also selected")
    expect(output).to include("File-level path does not prove runtime execution")

    markdown, error, status = cli("impact", "--explain", "--format", "markdown")
    expect(status).to be_success, error
    expect(markdown.gsub("&#95;", "_")).to include("direct target", "spec/requests/admin/orders_spec.rb",
      "additional target", "spec/contracts/routes_spec.rb")
  end

  it "keeps all warnings in JSON while showing only exact changed-path warnings by default" do
    changed = write("app/models/order.rb", "class Order; def call; name.constantize; end; end\n")
    6.times do |index|
      write("app/models/order_helper_#{index}.rb", "class OrderHelper#{index}; def call; name.constantize; end; end\n")
    end
    commit
    File.write(changed, "class Order; def call; name.constantize; end; end # changed\n")

    result = impact
    expect(result.fetch("warnings").size).to eq(7)
    expect(result.fetch("warning_scope").fetch("relevant").map { |warning| warning.fetch("path") }).to eq(["app/models/order.rb"])
    expect(result.fetch("warning_scope").fetch("global")).to be_empty
    expect(result.fetch("warning_scope").fetch("other_count")).to eq(6)

    output, error, status = cli("impact")
    expect(status).to be_success, error
    expect(output).to include("app/models/order.rb", "6 other")
    expect(output).not_to include("app/models/order_helper_5.rb")
    verbose, error, status = cli("impact", "--verbose")
    expect(status).to be_success, error
    expect(verbose).to include("app/models/order_helper_5.rb")
  end

  it "bounds representative explanations and preserves every reason in verbose output" do
    10.times do |index|
      write("app/services/worker_#{index}.rb", "class Worker#{index}; end\n")
    end
    write("spec/services/shared_spec.rb", "# fallback target\n")
    commit
    10.times do |index|
      write("app/services/worker_#{index}.rb", "class Worker#{index}; def call; true; end; end\n")
    end

    output, error, status = cli("impact", "--explain")
    expect(status).to be_success, error
    expect(output.lines.grep(/direct target for/).size).to eq(1)
    expect(output.lines.size).to be < 20
    expect(output).to include("Selected specs:", "spec/services/shared_spec.rb")
    expect(output).not_to include("raw ·", "unique")

    verbose, error, status = cli("impact", "--explain", "--verbose")
    expect(status).to be_success, error
    expect(verbose.lines.grep(/direct target for/).size).to eq(10)
    expect(verbose).to include("1 raw · 1 unique")
    expect(impact.fetch("selection_evidence").fetch("spec/services/shared_spec.rb").size).to eq(10)
  end

  it "bounds long caller paths and reports omitted links while keeping full JSON evidence" do
    write("app/models/seed.rb", "class Seed; end\n")
    12.times do |index|
      target = index.zero? ? "Seed.new" : "Step#{index - 1}.new"
      write("app/services/step#{index}.rb", "class Step#{index}; def call; #{target}; end; end\n")
    end
    write("spec/services/step11_spec.rb", "Step11.new\n")
    commit
    write("app/models/seed.rb", "class Seed; def call; true; end; end\n")

    output, error, status = cli("impact", "--explain")
    expect(status).to be_success, error
    expect(output.lines.size).to be < 30
    expect(output).to include("caller links toward the changed seed omitted")
    expect(impact.fetch("predecessors").size).to be >= 12
    summary = impact("--explain", "--summary")
    links = summary.dig("targets", "examples", 0, "caller_path", "links")
    expect(links).to include("total" => 12, "omitted" => 4)
    expect(links.fetch("examples").size).to eq(8)

    verbose, error, status = cli("impact", "--explain", "--verbose")
    expect(status).to be_success, error
    expect(verbose).not_to include("caller links toward the changed seed omitted")
    expect(verbose).to include("app/services/step0.rb", "app/models/seed.rb")
  end
end
