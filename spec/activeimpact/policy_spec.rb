# frozen_string_literal: true

require_relative "../support/repository"
require "json"
require "activeimpact/changes"
require "activeimpact/policy"

RSpec.describe "activeimpact policy" do
  include_context "a Git project"

  def method_source(lines)
    "class Example\n  def work\n" + ("    true\n" * lines) + "  end\nend\n"
  end

  def type_source(lines)
    "class Example\n" + ("  true\n" * lines) + "end\n"
  end

  def policy_source(method: 15, type: 150)
    "version: 1\nlimits:\n  method: #{method}\n  type: #{type}\nuncertain_references: advisory\n"
  end

  def check(base, *options)
    _output, error, status = cli("check-size", "--base", base, *options)
    [error, status]
  end

  def cli_at(directory, *args)
    lib = File.expand_path("../../lib", __dir__)
    exe = File.expand_path("../../exe/activeimpact", __dir__)
    Open3.capture3({"ACTIVEIMPACT_BASE" => nil}, RbConfig.ruby, "-I#{lib}", exe, *args,
      chdir: File.join(@root, directory))
  end

  it "loads limits and allows local flags to override them" do
    write(".activeimpact.yml", policy_source(method: 10))
    base = commit
    write("app/models/example.rb", method_source(12))

    error, status = check(base)
    expect(status).not_to be_success
    expect(error).to include("limit 10")
    expect(check(base, "--method-limit", "13").last).to be_success
  end

  it "keeps uncertain references at the advisory level" do
    write(".activeimpact.yml", policy_source)
    policy = ActiveImpact::Policy.new(Struct.new(:root).new(@root))

    expect(policy.uncertain_references).to eq("advisory")
    expect(policy.limits).to eq(method_limit: 15, type_limit: 150)
  end

  it "reuses an unchanged worktree policy without another Git lookup" do
    write(".activeimpact.yml", policy_source)
    commit
    changes = ActiveImpact::Changes.new(root: @root)
    expect(changes).not_to receive(:baseline_policy)

    policy = ActiveImpact::Policy.new(changes)

    expect(policy.limits).to eq(method_limit: 15, type_limit: 150)
  end

  it "validates project roots and unions working roots with the trusted base" do
    write(".activeimpact.yml", "version: 1\nproject_roots:\n  - components/orders\n")
    base = commit
    write(".activeimpact.yml", "version: 1\nproject_roots:\n  - components/catalog\n")
    changes = ActiveImpact::Changes.new(root: @root, base: base)
    policy = ActiveImpact::Policy.new(changes, trusted: true)

    expect(policy.configured_roots).to contain_exactly("components/orders", "components/catalog")
    [
      "version: 1\nproject_roots: ../outside\n",
      "version: 1\nproject_roots:\n  - ../outside\n",
      "version: 1\nproject_roots:\n  - .hidden/package\n",
      "version: 1\nproject_roots:\n  - vendor/package\n",
      "version: 1\nproject_roots:\n  - a\\b\n"
    ].each do |source|
      write(".activeimpact.yml", source)
      expect { ActiveImpact::Policy.new(Struct.new(:root).new(@root)) }.to raise_error(ArgumentError, /policy/i)
    end
  end

  it "requires an explicit base for trusted policy mode" do
    expect(cli("check-size", "--trusted-policy").fetch(1)).to include("requires --base REF")
  end

  it "applies type limits and preserves the no-growth allowance" do
    write(".activeimpact.yml", policy_source(method: 10, type: 2))
    base = commit
    write("app/models/example.rb", type_source(3))

    error, status = check(base)
    expect(status).not_to be_success
    expect(error).to include("Example has 3 lines (limit 2,")
    base = commit
    write("app/models/example.rb", type_source(3) + "# unchanged debt\n")
    expect(check(base).last).to be_success
    write("app/models/example.rb", type_source(4))
    expect(check(base).first).to include("allowed here 3")
  end

  it "enforces the trusted base policy when a branch changes or removes it" do
    write(".activeimpact.yml", policy_source(method: 10))
    trusted_base = commit
    write("app/models/example.rb", method_source(12))
    write(".activeimpact.yml", policy_source(method: 20))

    error, status = check(trusted_base, "--trusted-policy", "--method-limit", "50")
    expect(status).not_to be_success
    expect(error).to include("limit 10")
    expect(check(trusted_base).last).to be_success

    File.delete(File.join(@root, ".activeimpact.yml"))
    error, status = check(trusted_base, "--trusted-policy")
    expect(status).not_to be_success
    expect(error).to include("limit 10")
  end

  it "resolves trusted policy paths from a nested project root" do
    write("shop/.activeimpact.yml", policy_source(method: 10))
    base = commit
    write("shop/app/models/example.rb", method_source(12))

    _output, error, status = cli_at("shop", "check-size", "--base", base, "--trusted-policy")
    expect(status).not_to be_success
    expect(error).to include("limit 10")
  end

  it "rejects a symlinked policy in the trusted base" do
    write("config/policy.yml", policy_source)
    File.symlink("config/policy.yml", File.join(@root, ".activeimpact.yml"))
    base = commit

    _output, error, status = cli("check-size", "--base", base, "--trusted-policy")
    expect(status).not_to be_success
    expect(error).to include("trusted base must be a regular file")
  end

  it "rejects malformed or unsafe YAML without echoing its contents" do
    invalid = [
      "version: 2\n",
      "version: 1\nversion: 1\n",
      "version: 1\nlimits: &limits\n  method: 15\n  type: 150\nextra: *limits\n",
      "version: !ruby/object:Object {}\n",
      "version: 1\nlimits:\n  method: 'private-marker'\n",
      "version: 1\nlimits:\n  method: 0\n",
      "version: 1\nlimits:\n  method: 1001\n",
      "version: 1\n---\nversion: 1\n",
      "version: 1\nuncertain_references: blocking\n",
      "version: 1\nunknown: private-marker\n"
    ]

    invalid.each do |source|
      write(".activeimpact.yml", source)
      expect { ActiveImpact::Policy.new(Struct.new(:root).new(@root)) }.to raise_error(ArgumentError, /policy/i)
    end

    write(".activeimpact.yml", "version: 1\nlimits:\n  method: 'private-marker'\n")
    _output, error, status = cli("check-size")
    expect(status).not_to be_success
    expect(error).to include("policy")
    expect(error).not_to include("private-marker")
  end

  it "loads a selected safe relative policy and rejects unsafe paths" do
    write("config/impact.yml", policy_source(method: 10))
    base = commit
    write("app/models/example.rb", method_source(12))
    expect(check(base, "--policy", "config/impact.yml").first).to include("limit 10")
    _output, verify_error, status = cli("verify", "--base", base, "--policy", "config/impact.yml")
    expect(status).not_to be_success
    expect(verify_error).to include("limit 10")
    expect(check(base, "--policy", "../outside.yml").first).to include("relative")
    expect(check(base, "--policy", "/outside.yml").first).to include("relative")
    expect(check(base, "--policy", "missing.yml").first).to include("missing")

    File.symlink("config/impact.yml", File.join(@root, "linked.yml"))
    expect(check(base, "--policy", "linked.yml").first).to include("regular file")
  end

  it "keeps defaults when absent and never boots application code" do
    write("app/models/example.rb", "class Example; end\n")
    write("config/application.rb", "raise 'application booted'\n")
    base = commit
    before = JSON.parse(cli("snapshot", "--json").first)
    write(".activeimpact.yml", policy_source)

    after, error, status = cli("snapshot", "--json")
    expect(status).to be_success, error
    expect(JSON.parse(after).dig("snapshot", "totals")).to eq(before.dig("snapshot", "totals"))
    expect(check(base).last).to be_success
  end

  it "bounds policy size and rejects an explicitly missing file" do
    write(".activeimpact.yml", "x" * 16_385)
    _output, error, status = cli("check-size")
    expect(status).not_to be_success
    expect(error).to include("exceeds 16384 bytes")

    File.delete(File.join(@root, ".activeimpact.yml"))
    expect(cli("check-size", "--policy", "missing.yml").fetch(1)).to include("missing")
  end
end
