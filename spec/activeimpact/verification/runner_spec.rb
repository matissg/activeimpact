# frozen_string_literal: true

require "json"
require "activeimpact/verification/scope"
require_relative "../../support/repository"

RSpec.describe "Project verification" do
  include_context "a Git project"

  def plan(*args)
    output, error, status = cli("plan", "--json", *args)
    expect(status).to be_success, error
    JSON.parse(output)
  end

  def executable(path, commands)
    File.chmod(0o755, write(path, "#!/bin/sh\n#{commands}\n"))
  end

  def verify(*args)
    executable("bin/bundle", 'printf "%s\\n" "$@" >> steps')
    cli("verify", *args, env: {"PATH" => "#{@root}/bin:#{ENV.fetch("PATH")}"})
  end

  def steps
    File.readlines(File.join(@root, "steps"), chomp: true)
  end

  it "combines committed, staged, unstaged and untracked paths relative to a nested project" do
    write("outside/spec/irrelevant_spec.rb")
    write("shop/app/models/order.rb")
    write("shop/spec/models/order_spec.rb")
    write("shop/spec/components/tile_component_spec.rb")
    write("shop/spec/requests/admin/orders_spec.rb")
    write("shop/spec/lib/tools/export_spec.rb")
    write("shop/spec/models/unrelated_spec.rb")
    base = commit
    git("update-ref", "refs/remotes/origin/main", base)
    write("shop/app/components/tile_component.html.erb")
    commit
    write("shop/app/controllers/admin/orders_controller.rb")
    git("add", ".")
    write("shop/app/models/order.rb", "class Order; end")
    write("shop/lib/tools/export.rb")
    write("shop/spec/system/cart_spec.rb")
    write("outside/spec/new_spec.rb")
    @root = File.join(@root, "shop")
    result = plan
    expect(result.fetch("schema_version")).to eq(1)
    expect(result.fetch("base")).to eq(base)
    expect(result.fetch("targets")).to eq(%w[spec/components/tile_component_spec.rb spec/lib/tools/export_spec.rb
      spec/models/order_spec.rb spec/requests/admin/orders_spec.rb spec/system/cart_spec.rb])
    expect(result.fetch("unmapped")).to be_empty
  end

  it "maps views, deleted files and conventional app directories without redundant targets" do
    write("spec/requests/admin/orders/index_spec.rb")
    write("spec/requests/admin/other_spec.rb")
    write("spec/jobs/notify_spec.rb")
    write("spec/services/ship_spec.rb")
    write("spec/policies/check_spec.rb")
    source = write("app/services/ship.rb")
    commit
    File.delete(source)
    write("app/views/admin/orders/index.html.erb")
    write("app/jobs/notify.rb")
    write("app/policies/check.rb")
    write("app/models/uncovered.rb")
    write("spec/jobs/notify_spec.rb", "# changed")
    result = plan
    expect(result.fetch("targets")).to eq(%w[spec/jobs/notify_spec.rb spec/policies/check_spec.rb
      spec/requests/admin/orders/index_spec.rb spec/services/ship_spec.rb])
    expect(result.fetch("unmapped")).to eq(["app/models/uncovered.rb"])
  end

  it "passes paths as separate arguments after quality and system preparation" do
    %w[spec/rails_helper.rb spec/support/browser_spec.rb spec/factories/item_spec.rb spec/fixtures/data_spec.rb].each { |p| write(p) }
    write("spec/system/a file_spec.rb")
    write("spec/models/line\nbreak_spec.rb")
    executable("bin/quality", 'echo "$ACTIVEIMPACT_BASE" >> steps')
    executable("bin/prepare", "echo prepared >> steps")
    output, error, status = verify("--quality", "bin/quality", "--prepare", "bin/prepare")
    expect(status).to be_success, output + error
    expect(File.read(File.join(@root, "steps"))).to eq("#{git("rev-parse", "HEAD")}\nprepared\nexec\nrspec\nspec/models/line\nbreak_spec.rb\nspec/system/a file_spec.rb\n")
  end

  it "does not run preparation or fall back to the full suite when the plan is empty" do
    executable("bin/prepare", "exit 12")
    write("spec/support/helper.rb")
    output, error, status = verify("--prepare", "bin/prepare")
    expect(status).to be_success, error
    expect(output).to include("No spec targets")
    expect(File).not_to exist(File.join(@root, "steps"))
  end

  it "enables recursive coverage only on request and propagates the RSpec result" do
    write("app/models/shop/order.rb")
    write("spec/models/shop/order_spec.rb")
    executable("bin/bundle", 'echo "$COVERAGE $COVERAGE_SNIPPETS $COVERAGE_ONLY" >> steps; exit 9')
    env = {"PATH" => "#{@root}/bin:#{ENV.fetch("PATH")}"}
    expect(cli("verify", "--coverage", env: env).last.exitstatus).to eq(9)
    write("spec/requests/orders_spec.rb")
    expect(cli("verify", "--coverage", env: env).last.exitstatus).to eq(9)
    expect(steps).to eq(["1 1 #{@root}/app/models/**/*", "1 1 #{@root}/app/**/*"])
  end

  it "scopes coverage to services when service specs are the only targets" do
    write("app/services/orders/submit.rb")
    write("spec/services/orders/submit_spec.rb")
    executable("bin/bundle", 'echo "$COVERAGE $COVERAGE_SNIPPETS $COVERAGE_ONLY" >> steps; exit 9')
    env = {"PATH" => "#{@root}/bin:#{ENV.fetch("PATH")}"}

    expect(cli("verify", "--coverage", env: env).last.exitstatus).to eq(9)
    expect(steps).to eq(["1 1 #{@root}/app/services/**/*"])
  end

  it "includes indirect callers only when impact analysis is requested" do
    write("spec/orders/billing_spec.rb", "Service.call")
    write("app/services/service.rb", "class Service; def call; Account.find; end; end")
    commit
    write("app/models/account.rb", "class Account; end")
    expect(verify.last).to be_success
    expect(File).not_to exist(File.join(@root, "steps"))
    expect(verify("--impact").last).to be_success
    expect(steps).to eq(%w[exec rspec spec/orders/billing_spec.rb])
  end

  it "counts overlapping fallback causes separately from unique selected specs" do
    25.times { |index| write("spec/services/fallback_#{index}_spec.rb", "") }
    write("app/services/first.rb", "class First; end\n")
    write("app/services/second.rb", "class Second; end\n")
    commit
    write("app/services/first.rb", "class First; def call; true; end; end\n")
    write("app/services/second.rb", "class Second; def call; true; end; end\n")

    result = plan
    expect(result).to include("selected_count" => 25, "eligible_spec_count" => 25,
      "direct_count" => 25, "additional_count" => 0, "near_full" => true, "fallback_count" => 2,
      "overlap_count" => 25)
    expect(result.fetch("targets").size).to eq(25)
    expect(result.fetch("fallback_causes").map { |cause| cause.fetch("raw_match_count") }).to eq([25, 25])
    expect(result.fetch("fallback_causes").map { |cause| cause.fetch("unique_contribution") }).to eq([25, 0])
  end

  it "applies the 80 percent recommendation boundary only with at least 20 eligible specs" do
    20.times { |index| write("spec/models/item_#{index}_spec.rb", "baseline\n") }
    commit
    16.times { |index| write("spec/models/item_#{index}_spec.rb", "changed\n") }
    expect(plan).to include("selected_count" => 16, "eligible_spec_count" => 20, "near_full" => true)
    commit
    15.times { |index| write("spec/models/item_#{index}_spec.rb", "changed again\n") }
    expect(plan).to include("selected_count" => 15, "eligible_spec_count" => 20, "near_full" => false)
  end

  it "resolves literal local .rspec requires and does not treat an unloaded support file as global" do
    write(".rspec", "# --require ./spec/commented_helper\n--require ./spec/metrics_helper\n--require=rails_helper\n-r spec_helper\n")
    write("spec/metrics_helper.rb", "METRICS = true\n")
    write("spec/commented_helper.rb", "COMMENTED = true\n")
    write("spec/rails_helper.rb", "")
    write("spec/spec_helper.rb", "")
    write("spec/support/unloaded.rb", "")
    scope = ActiveImpact::Verification::Scope.new(root: @root,
      paths: %w[spec/commented_helper.rb spec/metrics_helper.rb spec/support/unloaded.rb]).to_h

    helper = scope.fetch(:changes).find { |item| item[:path] == "spec/metrics_helper.rb" }
    support = scope.fetch(:changes).find { |item| item[:path] == "spec/support/unloaded.rb" }
    expect(helper).to include(kind: "rspec_require", certainty: "global")
    expect(scope.fetch(:changes).map { |item| item[:path] }).not_to include("spec/commented_helper.rb")
    expect(support).to include(kind: "spec_support", certainty: "potential")
    expect(scope.fetch(:recommend_full_suite)).to be(true)
    expect(ActiveImpact::Verification::Scope.new(root: @root, paths: ["spec/support/unloaded.rb"]).to_h.fetch(:recommend_full_suite)).to be(false)
  end

  it "keeps a removed literal helper classified as global setup" do
    write(".rspec", "--require ./spec/metrics_helper\n")
    helper = write("spec/metrics_helper.rb", "METRICS = true\n")
    scope = ActiveImpact::Verification::Scope.new(root: @root, paths: ["spec/metrics_helper.rb"]).to_h
    expect(scope.fetch(:recommend_full_suite)).to be(true)
    expect(scope.fetch(:changes).first).to include(path: "spec/metrics_helper.rb", certainty: "global")
    File.delete(helper)
    scope = ActiveImpact::Verification::Scope.new(root: @root, paths: ["spec/metrics_helper.rb"]).to_h
    expect(scope.fetch(:recommend_full_suite)).to be(true)
    expect(scope.fetch(:changes).first).to include(path: "spec/metrics_helper.rb", certainty: "global")
  end

  it "reports ambiguous .rspec requires without evaluating command substitutions" do
    write(".rspec", "--require $(touch should_not_exist)\n")
    scope = ActiveImpact::Verification::Scope.new(root: @root, paths: [".rspec"]).to_h

    expect(scope.fetch(:limitations).join).to include("dynamic or unsafe")
    expect(scope.fetch(:recommend_full_suite)).to be(true)
    expect(File).not_to exist(File.join(@root, "should_not_exist"))
  end

  it "does not follow a .rspec symlink outside the project root" do
    outside = Dir.mktmpdir
    File.write(File.join(outside, "rspec-options"), "--require ./spec/private_helper\n")
    File.symlink(File.join(outside, "rspec-options"), File.join(@root, ".rspec"))
    scope = ActiveImpact::Verification::Scope.new(root: @root, paths: [".rspec"]).to_h

    expect(scope.fetch(:limitations).join).to include("resolves outside the project")
    expect(scope.fetch(:changes).map { |item| item[:kind] }).not_to include("rspec_require")
  ensure
    FileUtils.remove_entry(outside) if outside && File.exist?(outside)
  end

  it "recommends the full suite before an empty plan skips RSpec for a globally loaded helper" do
    write(".rspec", "--require ./spec/metrics_helper\n")
    write("spec/metrics_helper.rb", "METRICS = true\n")
    commit
    write("spec/metrics_helper.rb", "METRICS = false\n")

    output, error, status = verify
    expect(status).to be_success, error
    expect(output).to include("focused verification is insufficient", "spec/metrics_helper.rb", "No spec targets found. RSpec skipped.")
    expect(File).not_to exist(File.join(@root, "steps"))
  end

  it "escapes paths in Markdown and rejects contradictory output formats" do
    path = "spec/models/line|`<tag>\nbreak_spec.rb"
    write(path, "baseline\n")
    commit
    write(path, "changed\n")
    output, error, status = cli("impact", "--format", "markdown", "--explain")
    expect(status).to be_success, error
    expect(output).to include("&#124;", "&#96;", "&lt;tag&gt;", "&#10;")
    expect(output).not_to include("<tag>", path)
    expect(output).to include("No test results")
    _output, error, status = cli("impact", "--format", "markdown", "--json")
    expect(status).not_to be_success
    expect(error).to include("cannot be combined")
  end

  it "stops before RSpec on size and quality failures and returns the failing exit status" do
    write("spec/system/test_spec.rb")
    executable("bin/quality", "echo failed >> steps; exit 7")
    source = write("lib/large.rb", "def large\n#{"one\n" * 16}end\n")
    expect(verify("--quality", "bin/quality").last).not_to be_success
    expect(File).not_to exist(File.join(@root, "steps"))
    File.delete(source)
    expect(verify("--quality", "bin/quality").last.exitstatus).to eq(7)
    expect(steps).to eq(["failed"])
  end
end
