# frozen_string_literal: true

require "activeimpact/verification/receipt"
require_relative "../../support/repository"

RSpec.describe ActiveImpact::Verification::Receipt do
  include_context "a local project"

  it "publishes a complete receipt atomically at a new path outside the project" do
    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      path = File.join(directory, "receipt.json")
      receipt = {schema_version: 1, result: "passed", identity: {status: "current"}}

      writer = described_class.new(path, root: @root)

      expect(writer.write(receipt)).to be(true)
      expect(JSON.parse(File.read(path))).to eq(JSON.parse(JSON.generate(receipt)))
      expect(File.stat(path).mode & 0o777).to eq(0o600)
    end
  end

  it "rejects existing paths and destinations inside the analyzed project" do
    existing = File.join(@root, "receipt.json")
    File.write(existing, "keep")

    expect { described_class.new(existing, root: @root) }.to raise_error(ArgumentError)
    expect { described_class.new(File.join(@root, "new.json"), root: @root) }.to raise_error(ArgumentError)
    expect(File.read(existing)).to eq("keep")
  end

  it "does not replace a destination created after validation" do
    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      path = File.join(directory, "receipt.json")
      writer = described_class.new(path, root: @root)
      File.write(path, "keep")

      expect { writer.write(result: "passed") }.to raise_error(ArgumentError, "Receipt destination must be new")
      expect(File.read(path)).to eq("keep")
    end
  end

  it "leaves no destination when interrupted before atomic publication" do
    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      path = File.join(directory, "receipt.json")
      writer = described_class.new(path, root: @root)
      allow(File).to receive(:link).and_wrap_original do |original, *args|
        original.call(*args)
        raise Interrupt
      end

      expect { writer.write(result: "passed") }.to raise_error(Interrupt)
      expect(File).not_to exist(path)
    end
  end
end
