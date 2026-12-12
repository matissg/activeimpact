# frozen_string_literal: true

require "json"
require_relative "../support/repository"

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
