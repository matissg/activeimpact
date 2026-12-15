# frozen_string_literal: true

require "activeimpact/changes"
require_relative "../support/repository"

RSpec.describe ActiveImpact::Changes do
  include_context "a Git project"

  it "reuses only baseline paths while refreshing tracked and untracked paths" do
    write("lib/item.rb", "class Item; end\n")
    base = commit
    project = described_class.new(root: @root, base: base)
    baseline_query = ["ls-tree", "-r", "--name-only", "-z", "--full-tree", base]
    allow(project).to receive(:git).and_call_original
    first = project.input_paths
    first[:baseline].first.replace("caller mutation")
    first[:baseline].clear

    write("spec/new_spec.rb", "describe Item do; end\n")
    second = project.input_paths
    write("lib/another.rb", "class Another; end\n")
    git("add", "lib/another.rb")
    latest = project.input_paths

    expect(project).to have_received(:git).with(*baseline_query).once
    expect(second[:baseline]).to eq(["lib/item.rb"])
    expect(second[:untracked]).to include("spec/new_spec.rb")
    expect(latest[:baseline]).to eq(["lib/item.rb"])
    expect(latest[:tracked]).to include("lib/another.rb")
  end

  it "does not cache a failed baseline path listing" do
    write("lib/item.rb", "class Item; end\n")
    base = commit
    project = described_class.new(root: @root, base: base)
    baseline_query = ["ls-tree", "-r", "--name-only", "-z", "--full-tree", base]
    attempts = 0
    allow(project).to receive(:git).and_wrap_original do |original, *arguments, **options|
      if arguments == baseline_query
        attempts += 1
        raise ArgumentError, "temporary Git failure" if attempts == 1
      end
      original.call(*arguments, **options)
    end

    expect { project.input_paths }.to raise_error(ArgumentError, "temporary Git failure")
    expect(project.input_paths[:baseline]).to eq(["lib/item.rb"])
    expect(attempts).to eq(2)
  end
end
