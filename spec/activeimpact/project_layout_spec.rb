# frozen_string_literal: true

require_relative "../support/repository"
require "timeout"
require "activeimpact/project_layout"
require "activeimpact/verification/spec_inventory"
require "activeimpact/audit"

RSpec.describe ActiveImpact::ProjectLayout do
  include_context "a local project"

  it "keeps a Rails app one directory below the repository root in the spec inventory" do
    model = "store/app/models/quote.rb"
    target = "store/spec/models/quote_spec.rb"
    write("store/Gemfile")
    write("store/config/application.rb")
    write(model, "class Quote; end\n")
    write(target, "RSpec.describe Quote do; end\n")

    layout = described_class.new(@root)
    expect(layout.roots).to include("store")
    expect(layout.owner(model)).to eq("store")
    expect(layout.owner(target)).to eq("store")
    expect(layout.owner("storefront/app/models/quote.rb")).to eq(".")
    expect(layout.local_path(target)).to eq("spec/models/quote_spec.rb")
    expect(layout.spec_roots).to contain_exactly("store/spec")

    inventory = Timeout.timeout(2) do
      ActiveImpact::Verification::SpecInventory.new(@root, layout: layout)
    end
    expect(inventory.specs).to contain_exactly(target)
    expect(inventory.eligible?(target)).to be(true)
    expect(inventory.select(model, fallback: false)).to eq([[target], :exact, nil])
  end

  it "indexes cache, build and log namespaces but prunes generated trees and links" do
    write("apps/store/Gemfile")
    write("apps/store/config/application.rb")
    write("lib/cache/ttl.rb", "module Cache; class Ttl; end; end\n")
    write("spec/lib/cache/ttl_spec.rb")
    write("apps/store/app/models/cache/entry.rb")
    write("apps/store/lib/cache/value.rb")
    write("apps/store/lib/build/step.rb")
    write("apps/store/spec/lib/cache/value_spec.rb")
    write("apps/store/spec/interactions/cache/entry_spec.rb")
    write("apps/store/spec/lib/log/logger_spec.rb")
    write("cache/generated.rb")
    write("build/generated.rb")
    write("log/generated.rb")
    write("tmp/cache/generated.rb")
    write("vendor/cache/generated.rb")
    write("components/cache/package.yml")
    write("apps/store/lib/.build/generated.rb")
    write("apps/store/spec/fixtures/cache/fixture_spec.rb")
    File.symlink(File.join(@root, "apps/store/spec/lib/cache/value_spec.rb"),
      File.join(@root, "apps/store/spec/lib/cache/linked_spec.rb"))

    layout = described_class.new(@root)
    inventory = ActiveImpact::Verification::SpecInventory.new(@root, layout: layout)
    index = ActiveImpact::Audit::Index.new(@root, layout: layout)

    expect(layout.roots).to include("apps/store")
    expect(layout.roots).not_to include("components/cache")
    expect(inventory.specs).to contain_exactly("spec/lib/cache/ttl_spec.rb",
      "apps/store/spec/lib/cache/value_spec.rb", "apps/store/spec/interactions/cache/entry_spec.rb",
      "apps/store/spec/lib/log/logger_spec.rb")
    expect(index.files.keys).to include("lib/cache/ttl.rb", "apps/store/app/models/cache/entry.rb",
      "apps/store/lib/cache/value.rb", "apps/store/lib/build/step.rb")
    expect(index.files.keys).not_to include("cache/generated.rb", "build/generated.rb", "log/generated.rb",
      "tmp/cache/generated.rb", "vendor/cache/generated.rb", "apps/store/lib/.build/generated.rb")
  end

  it "rejects an inconsistent owner-relative spec path without looping" do
    target = "spec/models/quote_spec.rb"
    write(target, "RSpec.describe Quote do; end\n")
    layout = instance_double(ActiveImpact::ProjectLayout, roots: ["."], omissions: [],
      owner: ".", local_path: "outside/spec/models/quote_spec.rb", spec?: true)

    expect do
      Timeout.timeout(2) do
        ActiveImpact::Verification::SpecInventory.new(@root, layout: layout)
      end
    end.to raise_error(ArgumentError, /outside the owner spec root/)
  end

  it "discovers package-only, engine and nested Rails roots while pruning app components and fixtures" do
    write("components/orders/package.yml", "enforce_dependencies: true\n")
    write("components/orders/spec/services/total_spec.rb")
    write("engines/billing/billing.gemspec")
    write("engines/billing/lib/billing.rb")
    write("apps/store/Gemfile")
    write("apps/store/config/application.rb")
    write("apps/store/app/models/item.rb")
    write("apps/store/spec/models/item_spec.rb")
    write("app/components/card.rb")
    write("vendor/components/example/app/example.rb")
    write("benchmark/fixtures/components/fake/package.yml")

    layout = described_class.new(@root)

    expect(layout.roots).to contain_exactly(".", "components/orders", "engines/billing", "apps/store")
    expect(layout.code_roots).to contain_exactly("app", "engines/billing/lib", "apps/store/app", "apps/store/config")
    expect(layout.spec_roots).to contain_exactly("components/orders/spec", "apps/store/spec")
    expect(layout.owner("components/orders/spec/services/total_spec.rb")).to eq("components/orders")
    expect(layout.owner("app/components/card.rb")).to eq(".")
    expect(layout.roots).not_to include("benchmark/fixtures/components/fake", "vendor/components/example")
    expect(layout.owner("store/app/models/example.rb")).to eq(".")
    expect(layout.owner("storefront/app/models/example.rb")).to eq(".")
  end

  it "keeps a marked package visible but reports an unsafe manifest" do
    write("components/unsafe/package.yml", "enforce_dependencies: &value true\ncopy: *value\n")
    write("components/unsafe/app/models/example.rb")

    layout = described_class.new(@root)

    expect(layout.roots).to include("components/unsafe")
    expect(layout.omissions).to include("package manifest at components/unsafe/package.yml is not bounded safe YAML")
  end

  it "keeps directory access failures visible as an incomplete inventory" do
    write("components/orders/package.yml", "enforce_dependencies: true\n")
    allow(Dir).to receive(:each_child).and_wrap_original do |original, path, *args, **kwargs, &block|
      raise Errno::EACCES, path if path == File.join(@root, "components/orders")
      original.call(path, *args, **kwargs, &block)
    end

    layout = described_class.new(@root)

    expect(layout.omissions).to include("project directory components/orders could not be inspected")
  end

  it "bounds empty-directory expansion as well as discovered files" do
    write("empty/first/file.txt")
    write("empty/second/file.txt")
    stub_const("ActiveImpact::ProjectLayoutDiscovery::MAX_PATHS", 2)

    layout = described_class.new(@root)

    expect(layout.omissions).to include("layout discovery stopped at 2 paths")
  end
end
