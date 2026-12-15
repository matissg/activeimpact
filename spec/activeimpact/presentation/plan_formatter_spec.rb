# frozen_string_literal: true

require "json"
require_relative "../../support/repository"

RSpec.describe "Plan and impact presentation" do
  include_context "a Git project"

  def output(*args, env: {})
    result, error, status = cli(*args, env: env)
    expect(status).to be_success, error
    result
  end

  it "shows a direct plan and the additional caller spec from one fixture" do
    write("lib/catalog.rb", "class Catalog; end\n")
    write("lib/catalog_service.rb", "class CatalogService; def call; Catalog.new; end; end\n")
    write("spec/lib/catalog_spec.rb", "Catalog.new\n")
    write("spec/lib/catalog_service_spec.rb", "CatalogService.new.call\n")
    base = commit
    write("lib/catalog.rb", "class Catalog; def all; []; end; end\n")

    plan = output("plan", "--base", base)
    impact = output("impact", "--base", base)
    markdown = output("impact", "--base", base, "--format", "markdown")
    expanded = output("impact", "--base", base, "--verbose")

    expect(plan).to include("RSpec plan · changed files only · no tests run", "Base #{base} · 1 changed path",
      "1 of 2 specs selected (50.0%)", "0 changed specs · 1 further exact match · 0 fallback-only specs",
      "spec/lib/catalog_spec.rb")
    expect(plan).not_to include("caller analysis")
    expect(impact).to include("Change impact · static caller analysis · no tests run",
      "1 changed path + 3 additional paths = 4 affected paths", "1 direct spec + 1 additional spec = 2 of 2 specs (100.0%)",
      "Caller analysis added 1 additional spec from 3 additional paths", "1 caller-linked spec was already selected",
      "spec/lib/catalog_service_spec.rb: additional target via lib/catalog_service.rb (exact spec convention)",
      "lib/catalog_service.rb:1")
    expect(markdown.gsub("&#95;", "_")).to include("# Change impact", "spec/lib/catalog_service_spec.rb", "lib/catalog_service.rb:1")
    expect(expanded).to include("Overlapping reasons:", "Target · spec/lib/catalog_service_spec.rb")
    expect(JSON.parse(output("impact", "--base", base, "--json"))).not_to have_key("direct_breakdown")
    expect(output("impact", "--base", base)).not_to include("Overlapping reasons:")
  end

  it "reports broad fallback when caller analysis finds no paths" do
    write("app/services/worker.rb", "class Worker; end\n")
    write("spec/services/worker_0_spec.rb", <<~SPEC)
      RSpec.describe "unlinked behavior" do
        it("still fails") { expect(false).to eq(true) }
      end
    SPEC
    7.times { |index| write("spec/services/worker_#{index + 1}_spec.rb", "RSpec.describe(1) { it { expect(true).to eq(true) } }\n") }
    base = commit
    write("app/services/worker.rb", "class Worker; def call; true; end; end\n")

    result = output("impact", "--base", base)

    expect(result).to include("8 direct specs + 0 additional specs = 8 of 8 specs (100.0%)",
      "Caller analysis found no additional paths or specs.",
      "Broad fallback: app/services/worker.rb → spec/services (8 spec matches).")

    File.chmod(0o755, write("bin/bundle", "#!/bin/sh\nprintf '%s\\n' \"$@\" > verify-args\nexec \"$BUNDLE_BIN_PATH\" \"$@\"\n"))
    verified, error, status = cli("verify", "--impact", "--base", base,
      env: {"PATH" => "#{@root}/bin:#{ENV.fetch("PATH")}"})

    expect(status.exitstatus).to eq(1), verified + error
    expect(File.read(File.join(@root, "verify-args"))).to include("spec/services/worker_0_spec.rb")
    expect(verified + error).to include("8 examples, 1 failure")
  end

  it "bounds a broad exact selection when caller analysis adds no specs" do
    6.times do |index|
      write("lib/item_#{index}.rb", "class Item#{index}; end\n")
      write("spec/lib/item_#{index}_spec.rb", "Item#{index}.new\n")
    end
    base = commit
    6.times { |index| write("lib/item_#{index}.rb", "class Item#{index}; def call; true; end; end\n") }

    result = output("impact", "--base", base)

    expect(result).to include("6 direct specs + 0 additional specs = 6 of 6 specs (100.0%)",
      "6 caller-linked specs were already selected", "Example selected spec: spec/lib/item_0_spec.rb.",
      "5 more target paths omitted; use --verbose or full --json for all.")
    expect(result).not_to include("Broad fallback:")
  end

  it "marks caller analysis incomplete and keeps empty plans in manual review" do
    write("lib/broken.rb", "class Broken; end\n")
    write("spec/lib/broken_spec.rb")
    base = commit
    write("lib/broken.rb", "class Broken\n")

    expect(output("impact", "--base", base)).to include("Caller analysis is incomplete", "Missing callers remain possible")

    write("README.md", "baseline\n")
    commit
    write("README.md", "changed\n")
    plan = output("plan")
    expect(plan).to include("No spec target is selected.", "Review the listed inventory gaps and unsupported executable paths before relying on selected specs.")
  end

  it "labels verification output as executable instead of claiming no tests ran" do
    write("lib/catalog.rb", "class Catalog; end\n")
    write("spec/lib/catalog_spec.rb", "Catalog.new\n")
    commit
    write("lib/catalog.rb", "class Catalog; def all; []; end; end\n")
    File.chmod(0o755, write("bin/bundle", "#!/bin/sh\nexit 0\n"))

    path = "#{@root}/bin:#{ENV.fetch("PATH")}"
    result = output("verify", env: {"PATH" => path})
    impact_result = output("verify", "--impact", env: {"PATH" => path})

    expect(result).to include("Verification plan · changed files only · execution status follows")
    expect(impact_result).to include("Verification plan · caller-aware scope · execution status follows")
    expect(result).not_to include("no tests run")
    expect(impact_result).not_to include("no tests run")
  end
end
