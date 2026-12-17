# frozen_string_literal: true

require "json"
require_relative "../support/repository"

RSpec.describe "Cache namespace changes" do
  include_context "a Git project"

  def report(command, *args)
    output, error, status = cli(command, "--json", *args)
    expect(status).to be_success, error
    JSON.parse(output)
  end

  def cache_project
    write("lib/cache/ttl.rb", "module Cache; class Ttl; def self.seconds = 30; end; end\n")
    write("lib/lease.rb", "require_relative \"cache/ttl\"\n\nclass Lease\n  def self.seconds = Cache::Ttl.seconds\nend\n")
    write("lib/label.rb", "class Label\n  def self.text = \"ok\"\nend\n")
    write("spec/lib/cache/ttl_spec.rb", "require_relative \"../../../lib/cache/ttl\"\nRSpec.describe(Cache::Ttl) { it(\"is positive\") { expect(described_class.seconds).to be_positive } }\n")
    write("spec/lib/lease_spec.rb", "require_relative \"../../lib/lease\"\nRSpec.describe(Lease) { it(\"lasts thirty seconds\") { expect(described_class.seconds).to eq(30) } }\n")
    write("spec/lib/label_spec.rb", "require_relative \"../../lib/label\"\nRSpec.describe(Label) { it(\"has text\") { expect(described_class.text).not_to be_empty } }\n")
    write("tmp/cache/generated_spec.rb")
    write("vendor/cache/generated.rb")
    write(".generated/cache/hidden_spec.rb")
    write("spec/fixtures/cache/fixture_spec.rb")
    commit
  end

  it "selects the failing changed cache spec with an unrelated passing spec" do
    base = cache_project
    write("spec/lib/cache/ttl_spec.rb", File.read(File.join(@root, "spec/lib/cache/ttl_spec.rb")).sub("be_positive", "eq(31)"))
    write("lib/label.rb", "class Label\n  def self.text = \"ready\"\nend\n")

    plan = report("plan", "--base", base)

    expect(plan.fetch("eligible_spec_count")).to eq(3)
    expect(plan.fetch("targets")).to contain_exactly("spec/lib/cache/ttl_spec.rb", "spec/lib/label_spec.rb")
    expect(plan.fetch("exclusions")).to be_empty
  end

  it "collects staged, unstaged and nonignored untracked cache paths" do
    base = cache_project
    write("lib/cache/ttl.rb", "module Cache\n  class Ttl\n    def self.seconds = 31\n  end\nend\n")
    git("add", "lib/cache/ttl.rb")
    write("spec/lib/cache/ttl_spec.rb", "require_relative \"../../../lib/cache/ttl\"\nRSpec.describe(Cache::Ttl) { it(\"is positive\") { expect(described_class.seconds).to eq(31) } }\n")
    write("spec/interactions/cache/lease_spec.rb", "RSpec.describe(Lease) { it(\"is cached\") { expect(true).to be(true) } }\n")

    plan = report("plan", "--base", base)

    expect(plan.fetch("changed")).to include("lib/cache/ttl.rb", "spec/lib/cache/ttl_spec.rb",
      "spec/interactions/cache/lease_spec.rb")
    expect(plan.fetch("targets")).to contain_exactly("spec/lib/cache/ttl_spec.rb",
      "spec/interactions/cache/lease_spec.rb")
  end

  it "maps a rename out of cache to the new runnable spec" do
    base = cache_project
    git("mv", "spec/lib/cache/ttl_spec.rb", "spec/lib/ttl_spec.rb")

    plan = report("plan", "--base", base)

    expect(plan.fetch("changed")).to include("spec/lib/cache/ttl_spec.rb", "spec/lib/ttl_spec.rb")
    expect(plan.fetch("targets")).to eq(["spec/lib/ttl_spec.rb"])
    expect(plan.fetch("recommendation").fetch("action")).to eq("selected_targets")
  end

  it "executes cache specs and expires evidence when a cache input changes" do
    base = cache_project
    write("lib/cache/ttl.rb", "module Cache; class Ttl; def self.seconds = 31; end; end\n")
    write("spec/lib/lease_spec.rb", File.read(File.join(@root, "spec/lib/lease_spec.rb")).sub("eq(30)", "eq(31)"))
    receipt = File.join(File.dirname(@root), "activeimpact-cache-#{File.basename(@root)}.json")

    output, error, status = cli("verify", "--base", base, "--impact", "--receipt", receipt)
    expect(status.exitstatus).to eq(0), output + error
    expect(output).to include("2 examples, 0 failures", "spec/lib/cache/ttl_spec.rb", "spec/lib/lease_spec.rb")

    output, error, status = cli("evidence", "--base", base, "--impact", "--receipt", receipt, "--json")
    expect(status.exitstatus).to eq(0), error
    expect(JSON.parse(output)).to include("status" => "satisfied")

    write("lib/cache/ttl.rb", File.read(File.join(@root, "lib/cache/ttl.rb")) + "# refreshed\n")
    output, error, status = cli("evidence", "--base", base, "--impact", "--receipt", receipt, "--json")
    expect(status.exitstatus).to eq(3), error
    expect(JSON.parse(output).fetch("reason_codes")).to include("stale_receipt")
  ensure
    FileUtils.rm_f(receipt)
  end
end
