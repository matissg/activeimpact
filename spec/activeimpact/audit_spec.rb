# frozen_string_literal: true

require "json"
require "activeimpact/audit"
require "activeimpact/audit/report_writer"
require "activeimpact/commands/snapshot"
require_relative "../support/repository"

RSpec.describe "Project audit" do
  include_context "a local project"

  def audit(*args)
    output, error, status = cli("audit", "--json", *args)
    expect(status).to be_success, error
    JSON.parse(output)
  end

  def rows(report)
    report.fetch("files").to_h { |row| [row.fetch("path"), row] }
  end

  it "indexes each source once for 30 domains and reuses the same evidence in all 120 reports" do
    names = Array.new(30) { |i| "Order#{i}" }
    names.each { |name| write("app/interactions/#{name}/submit.rb", "class #{name}; end") }
    write("spec/orders_spec.rb", names.map { |name| "#{name}.run!" }.join("\n"))
    write("app/assets/ignored.woff", "\x00")
    destination = File.join(@root, "results")
    expect(Prism).to receive(:parse).exactly(31).times.and_call_original
    report = ActiveImpact::Audit.new(@root).report
    ActiveImpact::Audit::ReportWriter.new(report).write(destination)
    expect(Dir.glob("app/interactions/*/*", base: destination).size).to eq(120)
    names.each_with_index do |name, i|
      usage = File.read(File.join(destination, "app/interactions/#{name}/usage.tsv"))
      expect(usage.lines.size).to eq(2)
      expect(usage).to include("spec/orders_spec.rb\t#{i + 1}\tcall\t#{name}")
    end
  end

  it "keeps console output bounded with or without a report directory" do
    40.times { |i| write("app/models/item_#{i}.rb", "class Item#{i}; end") }
    write("app/models/broken.rb", "class Broken")
    summary, error, status = cli("audit", "--output", "reports/run")
    expect(status).to be_success, error
    expect(summary.lines.size).to be <= 9
    expect(summary).to include("41 files", "Discovery incomplete", "warnings 1", "reports/run/summary.md")
    expect(summary).not_to include("item_39.rb", "broken.rb")
    expect(File.read(File.join(@root, "reports/run/summary.md"))).to include("broken.rb")
    expect(cli("audit").first.lines.size).to be <= 9
    expect(cli("audit", "--verbose").first).to include("app/models/item_39.rb", "broken.rb")
    expect(cli("audit", "--help").first).to include("--verbose")
  end

  it "escapes source paths in saved Markdown reports" do
    path = "app/services/line`break.rb"
    write(path, "class OddName; def call; true; end; end\n")
    cli("audit", "--output", "reports/before")
    write(path, "class OddName\n")
    cli("audit", "--compare", "reports/before/architecture.json", "--output", "reports/after")

    expect(File.read(File.join(@root, "reports/before/app/services/reachability.md"))).to include("line&#96;break.rb")
    expect(File.read(File.join(@root, "reports/before/app/services/structural.md"))).to include("line&#96;break.rb")
    expect(File.read(File.join(@root, "reports/after/summary.md"))).to include("line&#96;break.rb")
  end

  it "counts source groups and production relationships once while keeping test references separate" do
    write("app/models/invoice.rb", "class Invoice; end\n")
    write("app/services/order_submit.rb", <<~SOURCE)
      class OrderSubmit
        def first; Invoice.new; end
        def second; Invoice.new; end
        def third; Invoice.new; end
      end
    SOURCE
    write("app/interactions/orders/submit.rb", "class Submit; def call; OrderSubmit.new; end; end\n")
    write("app/interactions/base.rb", "class BaseInteraction; end\n")
    write("spec/services/order_submit_spec.rb", "Invoice.new\nOrderSubmit.new\n")
    write("spec/support/shared.rb", "SHARED = true\n")
    write("test/unit_test.rb", "assert true\n")
    report = audit
    expect(report.fetch("schema_version")).to eq(1)
    architecture = report.fetch("architecture")

    expect(architecture.fetch("groups").fetch("app/services").fetch("outgoing_static_groups")).to eq(["app/models"])
    expect(architecture.fetch("relationships")).to include({"from" => "app/services", "to" => "app/models", "evidence" => "static"})
    expect(architecture.fetch("relationships").size).to eq(2)
    expect(architecture.fetch("test_relationships")).to include({"from" => "spec", "to" => "app/models"})
    expect(architecture.fetch("groups").fetch("app/models").fetch("test_incoming_files")).to eq(1)
    expect(rows(report).fetch("app/models/invoice.rb")).to include(
      "production_caller_files" => 1, "production_dependency_files" => 0, "test_reference_files" => 1
    )
    expect(rows(report).fetch("app/services/order_submit.rb")).to include(
      "production_caller_files" => 1, "production_dependency_files" => 1
    )
    expect(architecture.fetch("parent_totals").fetch("app").fetch("files")).to eq(4)
    expect(architecture.fetch("parent_totals").fetch("app/interactions").fetch("files")).to eq(2)
    expect(architecture.fetch("totals").fetch("tests").fetch("files")).to eq(3)
    expect(architecture.fetch("totals").fetch("specs").fetch("files")).to eq(1)
    expect(architecture.fetch("totals").fetch("test_support").fetch("files")).to eq(1)
    expect(architecture.fetch("groups").values.sum { |group| group.fetch("files") }).to eq(architecture.fetch("totals").fetch("indexed_files"))
    expect(architecture.fetch("provenance")).to eq({"revision" => nil, "state" => "unknown"})
    summary, error, status = cli("audit", "--output", "reports/architecture")
    expect(status).to be_success, error
    expect(File.read(File.join(@root, "reports/architecture/summary.md"))).to include(
      "Cross-group relationships", "[app/services/order_submit.rb](app/services/reachability.md)",
      "Reachable", "Repeated method body groups"
    )
    expect(summary).to include("Architecture")
  end

  it "only writes reports on request and does not overwrite previous runs" do
    write("app/models/customer.rb", "class Customer; end")
    before = Dir.glob("**/*", base: @root)
    report = audit
    expect(Dir.glob("**/*", base: @root)).to eq(before)
    expect(audit("--output", "reports/local")).to eq(report)
    file = File.join(@root, "reports/local/audit.json")
    expect(JSON.parse(File.read(File.join(@root, "reports/local/architecture.json"))).fetch("schema_version")).to eq(1)
    expect(JSON.parse(File.read(file))).to eq(report)
    expect(cli("audit", "--output", "reports/local").last).not_to be_success
    expect(JSON.parse(File.read(file))).to eq(report)
  end

  it "reads optional Git provenance without allowing Git to refresh the project index" do
    system("git", "init", "--quiet", "-b", "main", chdir: @root)
    system("git", "config", "user.name", "Offline test", chdir: @root)
    system("git", "config", "user.email", "offline@example.test", chdir: @root)
    system("git", "commit", "--quiet", "--allow-empty", "-m", "Fixture", chdir: @root)
    commands = []
    allow(Open3).to receive(:capture3).and_wrap_original do |capture, *args, **options|
      commands << args
      capture.call(*args, **options)
    end

    provenance = ActiveImpact::Architecture::Overview.provenance(@root)
    expect(provenance[:revision]).to be_a(String)
    expect(provenance[:state]).to eq("clean")
    expect(commands).to eq([
      %w[git --no-optional-locks rev-parse HEAD],
      %w[git --no-optional-locks status --porcelain=v1 --untracked-files=normal -- .]
    ])
  end

  it "compares compact snapshots without treating metadata changes as structural changes" do
    write("app/services/submit.rb", "class Submit; def call; save!; end; end\n")
    cli("audit", "--output", "reports/before")
    snapshot_path = File.join(@root, "reports/before/architecture.json")
    before = File.read(snapshot_path)
    result, error, status = cli("audit", "--json", "--compare", snapshot_path)
    expect(status).to be_success, error
    comparison = JSON.parse(result).fetch("comparison")
    expect(comparison.fetch("relationships")).to eq({"added" => [], "removed" => []})
    expect(comparison.fetch("groups").values.flat_map { |group| group.fetch("metrics").values }.map { |metric| metric.fetch("delta") }.uniq).to eq([0])
    expect(comparison.fetch("groups").fetch("app/services")).to include("changed" => false)
    expect(File.read(snapshot_path)).to eq(before)
    cli("audit", "--compare", snapshot_path, "--output", "reports/after")
    expect(File.read(File.join(@root, "reports/after/summary.md"))).to include("No structural metric or relationship changed")

    versioned = JSON.parse(before)
    versioned["analyzer_version"] = "0.1.0.alpha.3"
    versioned["provenance"] = {"revision" => "another-observation", "state" => "dirty"}
    write("versioned.json", JSON.generate(versioned))
    changed_version, error, status = cli("audit", "--json", "--compare", "versioned.json")
    expect(status).to be_success, error
    version_comparison = JSON.parse(changed_version).fetch("comparison")
    expect(version_comparison.fetch("analyzer_version_changed")).to be(true)
    expect(version_comparison.fetch("groups").values.flat_map { |group| group.fetch("metrics").values }.map { |metric| metric.fetch("delta") }.uniq).to eq([0])
  end

  it "prints and saves complete snapshots without creating the report tree" do
    write("app/services/submit.rb", "class Submit; def call; save!; end; end\n")
    before = Dir.glob("**/*", base: @root).sort
    output, error, status = cli("snapshot", "--json")
    expect(status).to be_success, error
    payload = JSON.parse(output)
    expect(payload.fetch("schema_version")).to eq(1)
    expect(payload.fetch("snapshot")).to include("snapshot_kind" => "complete_architecture")
    expect(payload.fetch("comparison")).to be_nil
    expect(Dir.glob("**/*", base: @root).sort).to eq(before)

    _output, error, status = cli("snapshot", "--save", "architecture.json")
    expect(status).to be_success, error
    saved = JSON.parse(File.read(File.join(@root, "architecture.json")))
    expect(saved).to eq(payload.fetch("snapshot"))
    expect(Dir).not_to exist(File.join(@root, "reports"))
    expect(Dir.children(@root).grep(/activeimpact-snapshot/)).to be_empty

    _output, error, status = cli("audit", "--json", "--compare", "architecture.json")
    expect(status).to be_success, error
    compared, error, status = cli("snapshot", "--json", "--compare", "architecture.json")
    expect(status).to be_success, error
    expect(JSON.parse(compared).fetch("comparison").fetch("groups").values.map { |row| row.fetch("changed") }.uniq).to eq([false])
    cli("audit", "--output", "reports/from-audit")
    round_trip, error, status = cli("snapshot", "--json", "--compare", "reports/from-audit/architecture.json")
    expect(status).to be_success, error
    expect(JSON.parse(round_trip).fetch("comparison").fetch("groups").values.map { |row| row.fetch("changed") }.uniq).to eq([false])
    expect(cli("snapshot", "--help").first).to include("--save", "--compare")
  end

  it "rejects missing, colliding and existing snapshot paths without replacing inputs" do
    write("app/services/submit.rb", "class Submit; end\n")
    _output, error, status = cli("snapshot", "--compare", "missing.json", "--save", "new.json")
    expect(status).not_to be_success
    expect(error).to include("Cannot read architecture snapshot")
    expect(File).not_to exist(File.join(@root, "new.json"))

    cli("snapshot", "--save", "architecture.json")
    original = File.read(File.join(@root, "architecture.json"))
    _output, error, status = cli("snapshot", "--save", "architecture.json")
    expect(status).not_to be_success
    expect(error).to include("already exists")
    expect(File.read(File.join(@root, "architecture.json"))).to eq(original)
    _output, error, status = cli("snapshot", "--compare", "architecture.json", "--save", "architecture.json")
    expect(status).not_to be_success
    expect(error).to include("cannot replace its comparison input")
    expect(File.read(File.join(@root, "architecture.json"))).to eq(original)
  end

  it "removes a temporary snapshot when atomic installation fails" do
    target = File.join(@root, "architecture.json")
    allow(File).to receive(:link).and_raise(Errno::EPERM)

    expect { ActiveImpact::Commands::Snapshot.new.send(:save_snapshot, target, audit.fetch("architecture")) }
      .to raise_error(Errno::EPERM)
    expect(File).not_to exist(target)
    expect(Dir.children(@root).grep(/activeimpact-snapshot/)).to be_empty
  end

  it "rejects an invalid explicit snapshot before creating the report directory" do
    write("invalid.json", "{")
    _output, error, status = cli("audit", "--compare", "invalid.json", "--output", "reports/invalid")
    expect(status).not_to be_success
    expect(error).to include("Generate one with `activeimpact audit --output DIR`")
    expect(Dir).not_to exist(File.join(@root, "reports/invalid"))
  end

  it "rejects incompatible and malformed metric snapshots before report output" do
    write("app/models/item.rb", "class Item; end\n")
    valid = audit.fetch("architecture")
    valid["schema_version"] = 99
    write("incompatible.json", JSON.generate(valid))
    _output, error, status = cli("audit", "--compare", "incompatible.json", "--output", "reports/incompatible")
    expect(status).not_to be_success
    expect(error).to include("Incompatible architecture snapshot")
    expect(Dir).not_to exist(File.join(@root, "reports/incompatible"))

    valid = audit.fetch("architecture")
    valid["warnings"]["parse_failure"] = "many"
    write("malformed.json", JSON.generate(valid))
    _output, error, status = cli("audit", "--compare", "malformed.json", "--output", "reports/malformed")
    expect(status).not_to be_success
    expect(error).to include("warning counts")
    expect(Dir).not_to exist(File.join(@root, "reports/malformed"))

    valid = audit.fetch("architecture")
    valid.delete("test_relationships")
    write("malformed-relationships.json", JSON.generate(valid))
    _output, error, status = cli("audit", "--compare", "malformed-relationships.json", "--output", "reports/malformed-relationships")
    expect(status).not_to be_success
    expect(error).to include("test relationships")
    expect(Dir).not_to exist(File.join(@root, "reports/malformed-relationships"))

    valid = audit.fetch("architecture")
    valid.fetch("groups").fetch("app/models").delete("outgoing_static_groups")
    write("malformed-group.json", JSON.generate(valid))
    _output, error, status = cli("audit", "--compare", "malformed-group.json", "--output", "reports/malformed-group")
    expect(status).not_to be_success
    expect(error).to include("groups")
    expect(Dir).not_to exist(File.join(@root, "reports/malformed-group"))

    valid = audit.fetch("architecture")
    valid.fetch("groups").delete("app/models")
    write("truncated.json", JSON.generate(valid))
    _output, error, status = cli("audit", "--compare", "truncated.json", "--output", "reports/truncated")
    expect(status).not_to be_success
    expect(error).to include("observation counts")
    expect(Dir).not_to exist(File.join(@root, "reports/truncated"))

    valid = audit.fetch("architecture")
    valid.fetch("totals")["methods"] = "many"
    write("malformed-totals.json", JSON.generate(valid))
    _output, error, status = cli("audit", "--compare", "malformed-totals.json", "--output", "reports/malformed-totals")
    expect(status).not_to be_success
    expect(error).to include("totals")
    expect(Dir).not_to exist(File.join(@root, "reports/malformed-totals"))
  end

  it "shows group growth, structural changes and contraction separately" do
    submit = write("app/services/submit.rb", "class Submit\n  def call\n    save!\n  end\nend\n")
    write("app/models/archive.rb", "class Archive; end\n")
    write("app/jobs/retire.rb", "class Retire; end\n")
    cli("audit", "--output", "reports/before")

    write("app/services/submit.rb", <<~SOURCE)
      class Submit
        def call
          if enabled?
            Invoice.new
            Policy.new
          else
            false
          end
          save!
        end
      end
    SOURCE
    write("app/services/simple_a.rb", "class SimpleA; end\n")
    write("app/services/simple_b.rb", "class SimpleB; end\n")
    write("app/models/invoice.rb", "class Invoice; end\n")
    write("app/policies/order.rb", "class Policy; def allowed?; if enabled?; true; end; end; end\n")
    File.delete(File.join(@root, "app/jobs/retire.rb"))
    output, error, status = cli("audit", "--json", "--compare", "reports/before/architecture.json")
    expect(status).to be_success, error

    comparison = JSON.parse(output).fetch("comparison")
    services = comparison.fetch("groups").fetch("app/services")
    expect(services.fetch("status")).to eq("continuing")
    expect(services.fetch("metrics").fetch("ruby_lines")).to include("delta" => 8, "percent" => 160.0)
    expect(services.fetch("current_max_method")).to include("path" => "app/services/submit.rb", "decisions" => 1)
    expect(comparison.fetch("groups").fetch("app/jobs").fetch("status")).to eq("removed")
    expect(comparison.fetch("groups").fetch("app/models").fetch("metrics").fetch("methods")).to include("before" => 0, "after" => 0, "percent" => nil)
    expect(comparison.fetch("relationships").fetch("added")).to include(
      hash_including("from" => "app/services", "to" => "app/models", "current_example" => "app/services/submit.rb"),
      hash_including("from" => "app/services", "to" => "app/policies", "current_example" => "app/services/submit.rb")
    )
    expect(comparison.fetch("totals").fetch("methods")).to include("delta" => 1)
    service_observation = comparison.fetch("observations").find { |item| item.fetch("group") == "app/services" }
    expect(service_observation.fetch("signals")).to include(
      "maximum method decisions changed by 1 from app/services/submit.rb:2 (Submit#call) to app/services/submit.rb:2 (Submit#call)",
      "added 2 cross-group dependencies"
    )
    expect(File.exist?(submit)).to be(true)
  end

  it "shows physical and template line changes when a group has no Ruby methods" do
    write("app/views/orders/show.html.erb", "Orders\n")
    cli("audit", "--output", "reports/before")
    write("app/views/orders/show.html.erb", "Orders\nSummary\n")

    output, error, status = cli("audit", "--compare", "reports/before/architecture.json")
    expect(status).to be_success, error
    expect(output).to include("physical lines 1 → 2", "template lines 1 → 2")
    expect(output).to include("Ruby lines 0 → 0", "methods 0 → 0")
    report, error, status = cli("audit", "--json", "--compare", "reports/before/architecture.json")
    expect(status).to be_success, error
    signals = JSON.parse(report).fetch("comparison").fetch("observations")
      .find { |item| item.fetch("group") == "app/views" }.fetch("signals")
    expect(signals).to include("grew by 1 template physical line")
  end

  it "identifies different methods when a group's maximum decision count changes" do
    write("app/services/reconcile.rb", <<~SOURCE)
      class Legacy
        def old
          if first
            if second
              true
            end
          end
        end
      end
    SOURCE
    cli("audit", "--output", "reports/before")
    File.delete(File.join(@root, "app/services/reconcile.rb"))
    write("app/services/reconcile.rb", <<~SOURCE)
      class Current
        def new
          if first
            if second
              if third
                true
              end
            end
          end
        end
      end
    SOURCE

    output, error, status = cli("audit", "--json", "--compare", "reports/before/architecture.json")
    expect(status).to be_success, error
    comparison = JSON.parse(output).fetch("comparison")
    service = comparison.fetch("groups").fetch("app/services")
    expect(service.fetch("baseline_max_method")).to include("name" => "Legacy#old")
    expect(service.fetch("current_max_method")).to include("name" => "Current#new")
    expect(service.fetch("changed")).to be(true)
    signals = comparison.fetch("observations").find { |item| item.fetch("group") == "app/services" }.fetch("signals").join(" ")
    expect(signals).to include("Legacy#old", "Current#new")
  end

  it "reports directed relationship changes when size and method identity stay flat" do
    write("app/models/account.rb", "class Account; end")
    write("app/services/pricing.rb", "class Pricing; end")
    write("app/jobs/notify.rb", "class Notify; end")
    write("spec/orders_spec.rb", "Notify.new")
    controller = "app/controllers/orders_controller.rb"
    source = ->(call) { "class OrdersController; def price; #{call}; end; end" }
    write(controller, source.call("Account.new; Account.new; OrdersController.new"))
    baseline = "before.json"
    expect(cli("snapshot", "--save", baseline).last).to be_success
    write(controller, source.call("Pricing.new; Pricing.new; OrdersController.new"))
    write("spec/orders_spec.rb", "Account.new")

    output, error, status = cli("audit", "--json", "--compare", baseline, "--output", "reports/substitution")
    expect(status).to be_success, error
    comparison = JSON.parse(output).fetch("comparison")
    expect(comparison.fetch("relationships")).to eq(
      "added" => [{"from" => "app/controllers", "to" => "app/services", "evidence" => "static", "current_example" => controller}],
      "removed" => [{"from" => "app/controllers", "to" => "app/models", "evidence" => "static"}]
    )
    expect(comparison.fetch("groups").filter_map { |name, row| name if row.fetch("changed") }).to eq(%w[app/controllers app/models app/services])
    expect(comparison.dig("groups", "app/controllers", "metrics").values.map { |metric| metric.fetch("delta") }.uniq).to eq([0])
    expect(comparison.fetch("observations").map { |row| row.fetch("group") }).to eq(%w[app/controllers app/models app/services])
    markdown = File.read(File.join(@root, "reports/substitution/summary.md"))
    expect(markdown).to include("app/controllers", "app/models", "app/services", controller)
    expect(comparison.dig("reachability", "reachable")).to include("before" => 0, "after" => 0, "delta" => 0, "percent" => nil)
  end

  it "distinguishes pure additions and removals from a change of evidence kind" do
    write("app/models/order.rb", "class Order; end")
    path = "app/controllers/orders_controller.rb"
    write(path, "class OrdersController; def show; Order.new; end; end")
    expect(cli("snapshot", "--save", "static.json").last).to be_success
    write(path, 'class OrdersController; def show; "Order".constantize; end; end')
    expect(cli("snapshot", "--save", "dynamic.json").last).to be_success
    write(path, "class OrdersController; def show; true; end; end")
    expect(cli("snapshot", "--save", "no_links.json").last).to be_success

    [["dynamic.json", [], ["dynamic"]], ["no_links.json", ["dynamic"], []],
      ["static.json", ["dynamic"], ["static"]]].each do |base, added, removed|
      write(path, 'class OrdersController; def show; "Order".constantize; end; end') unless base == "dynamic.json"
      output, error, status = cli("snapshot", "--json", "--compare", base)
      expect(status).to be_success, error
      comparison = JSON.parse(output).fetch("comparison")
      expect(comparison.dig("relationships", "added").map { |row| row.fetch("evidence") }).to eq(added)
      expect(comparison.dig("relationships", "removed").map { |row| row.fetch("evidence") }).to eq(removed)
      expect(comparison.dig("groups", "app/controllers", "changed")).to be(true)
      expect(comparison.dig("groups", "app/models", "changed")).to be(true)
    end
  end

  it "bounds the terminal comparison while keeping every changed group in saved Markdown" do
    12.times do |index|
      write("app/interactions/domain_#{index}/submit.rb", "class Submit#{index}; end\n")
    end
    cli("audit", "--output", "reports/before")
    12.times do |index|
      write("app/interactions/domain_#{index}/submit.rb", "class Submit#{index}; end\n# expanded\n")
    end

    output, error, status = cli("audit", "--compare", "reports/before/architecture.json")
    expect(status).to be_success, error
    expect(output.lines.size).to be <= 20
    expect(output).to include("more changed groups")

    verbose, error, status = cli("audit", "--verbose", "--compare", "reports/before/architecture.json")
    expect(status).to be_success, error
    expect(verbose).to include("app/interactions/domain_11")

    cli("audit", "--compare", "reports/before/architecture.json", "--output", "reports/after")
    summary = File.read(File.join(@root, "reports/after/summary.md"))
    expect(summary).to include("app/interactions/domain_11")
    expect(summary).to include("Project totals changed", "Application Ruby lines", "test files")
  end

  it "qualifies comparisons with incomplete files in either snapshot" do
    write("app/models/item.rb", "class Item; end\n")
    cli("audit", "--output", "reports/before")
    write("app/models/item.rb", "class Item\n")
    current, error, status = cli("audit", "--json", "--compare", "reports/before/architecture.json")
    expect(status).to be_success, error
    incomplete = JSON.parse(current).fetch("comparison")
    expect(incomplete.fetch("confidence")).to eq("incomplete")
    expect(incomplete.fetch("incomplete_scope")).to include(
      "current_files" => ["app/models/item.rb"], "baseline_incomplete" => false
    )

    cli("audit", "--output", "reports/incomplete")
    write("app/models/item.rb", "class Item; end\n")
    output, error, status = cli("audit", "--compare", "reports/incomplete/architecture.json", "--output", "reports/after")
    expect(status).to be_success, error
    expect(output).to include("Baseline incomplete locations are not stored", "lower counts are not evidence of improvement")
    expect(output).to include("Warnings · parse_failure: 1 → 0 (-1 (-100.0%)) warnings")
    expect(JSON.parse(File.read(File.join(@root, "reports/after/audit.json"))).fetch("comparison")
      .fetch("incomplete_scope")).to include("current_files" => [], "baseline_incomplete" => true)
  end

  it "traces routes, nested constants, cross-domain calls, jobs and cyclic references without booting the app" do
    write("config/environment.rb", 'raise "do not execute"')
    write("config/routes.rb", "namespace :admin do\n resources :orders\nend")
    write("app/controllers/admin/orders_controller.rb", <<~SOURCE)
      module Admin
        class OrdersController
          def show
            Checkout::Submit.run!
          end
        end
      end
    SOURCE
    write("app/interactions/checkout/submit.rb", "module Checkout; class Submit; def run; compose(Charge); end; end; end")
    write("app/interactions/checkout/charge.rb", "module Checkout; class Charge; def call; Submit.run; ::ConfirmJob.perform_later; end; end; end")
    write("app/interactions/other/charge.rb", "class Charge; end")
    write("app/jobs/confirm_job.rb", "class ConfirmJob; end")
    write("app/views/admin/orders/show.html.erb", '<%= render "summary" %>')
    write("app/views/admin/orders/_summary.html.erb", "<%= BadgeComponent.new %>")
    write("app/components/badge_component.rb", "class BadgeComponent; end")
    write("app/components/badge_component.html.erb", "<strong>new</strong>")
    report = audit
    inventory = rows(report)
    %w[app/interactions/checkout/charge.rb app/jobs/confirm_job.rb app/components/badge_component.html.erb].each do |path|
      expect(inventory.fetch(path).fetch("classification")).to eq("entrypoint_reachable")
    end
    expect(inventory.fetch("app/interactions/other/charge.rb").fetch("classification")).to eq("no_reference_in_scope")
    expect(report.fetch("edges")).to include(hash_including("kind" => "enqueue", "line" => 1, "target" => "app/jobs/confirm_job.rb"))
    expect(report.fetch("warnings")).to be_empty
  end

  it "traces extensionless Ruby scripts and local requires without executing them" do
    write("exe/run", "#!/usr/bin/env ruby\nrequire \"project\"\nraise 'do not execute'")
    write("bin/setup", "#!/bin/sh\nexit 1")
    write("lib/project.rb", 'require_relative "project/setup"')
    write("lib/project/setup.rb", "raise 'do not execute'")
    inventory = rows(audit)
    expect(inventory).not_to have_key("bin/setup")
    expect(inventory.fetch("lib/project/setup.rb").fetch("classification")).to eq("entrypoint_reachable")
  end

  it "audits Rails API applications without assuming views or ActionController::Base" do
    write("config/application.rb", "config.api_only = true\n")
    write("config/routes.rb", "resources :groups\n")
    write("app/controllers/application_controller.rb", "class ApplicationController < ActionController::API; end\n")
    write("app/controllers/groups_controller.rb", "class GroupsController < ApplicationController; def index; Group.all; end; end\n")
    write("app/models/group.rb", "class Group; end\n")
    write("app/services/group_query.rb", "class GroupQuery; def call; Group.all; end; end\n")
    write("spec/requests/groups_spec.rb", "GroupsController.new\n")

    report = audit
    architecture = report.fetch("architecture")
    expect(rows(report).keys.grep(%r{\Aapp/views/})).to be_empty
    expect(architecture.fetch("groups").keys).to include("app/controllers", "app/models", "app/services")
    expect(report.fetch("edges")).to include(hash_including("kind" => "route", "target" => "app/controllers/groups_controller.rb"))
    expect(rows(report).fetch("app/controllers/application_controller.rb").fetch("classification")).to eq("entrypoint_reachable")
  end

  it "summarizes a Ruby project organized only under lib" do
    write("lib/catalog.rb", "class Catalog; end\n")
    write("lib/tasks/catalog.rake", "task :catalog do; end\n")
    architecture = audit.fetch("architecture")
    expect(architecture.fetch("groups").keys).to eq(["lib"])
    expect(architecture.fetch("totals").fetch("application")).to include("files" => 0, "physical_lines" => 0)
    expect(architecture.fetch("totals").fetch("library")).to include("files" => 2, "physical_lines" => 2)
  end

  it "separates specs, dynamic lookup, framework conventions and missing evidence" do
    write("app/models/customer.rb", "class Customer; end")
    write("app/models/unused.rb", "class Unused; end")
    write("app/models/discount.rb", "class Discount; end")
    write("app/helpers/billing_helper.rb", "module BillingHelper; end")
    write("app/views/devise/passwords/new.html.erb")
    write("lib/tasks/reports.rake", "task :reports do; end")
    write("spec/order_spec.rb", "Customer.new")
    write("app/services/invoice.rb", '# Unused.new
      "Unused"; "Discount".safe_constantize; key.constantize')
    report = audit
    inventory = rows(report)
    expect(inventory.fetch("app/models/unused.rb").fetch("classification")).to eq("no_reference_in_scope")
    expect(inventory.fetch("app/models/customer.rb").fetch("classification")).to eq("spec_only")
    expect(inventory.fetch("app/models/discount.rb").fetch("classification")).to eq("dynamic_only")
    expect(inventory.fetch("app/helpers/billing_helper.rb").fetch("classification")).to eq("framework_convention")
    expect(inventory.fetch("lib/tasks/reports.rake").fetch("classification")).to eq("framework_convention")
    expect(inventory.fetch("app/views/devise/passwords/new.html.erb").fetch("classification")).to eq("framework_convention")
    expect(report.fetch("warnings").join).to include("app/services/invoice.rb:2")
    expect(report.fetch("limitations").join).to include("manual review")
  end

  it "reports incomplete discovery, skips binary assets and avoids suggesting removal" do
    write("app/assets/fonts/type.woff2", "\xff\x00")
    write("app/models/broken.rb", "class Broken")
    write("app/models/fine.rb", "class Fine; end")
    report = audit
    expect(rows(report).keys).to eq(%w[app/models/broken.rb app/models/fine.rb])
    expect(rows(report).fetch("app/models/broken.rb").fetch("classification")).to eq("incomplete")
    expect(report.fetch("warnings").size).to eq(1)
    expect(report.fetch("warnings").first).to include("broken.rb")
    expect(report.fetch("complete")).to be(false)
    expect(report.to_s).not_to include("safe_to_delete", "high_confidence_unreachable")
  end

  it "finds identical nontrivial method bodies, counts decisions and records effect evidence" do
    %w[Invoice Quote].each do |name|
      write("app/services/#{name.downcase}.rb", <<~SOURCE)
        class #{name}
          def submit
            return if missing? || paused?
            save!
            true
          end
        end
      SOURCE
    end
    report = audit
    expect(report.fetch("duplicates")).to eq([["app/services/invoice.rb:2", "app/services/quote.rb:2"]])
    expect(report.fetch("files").first.fetch("methods").first).to include("decisions" => 2, "name" => "Invoice#submit")
    expect(report.fetch("files").first.fetch("effects")).to include("write")
  end
end
