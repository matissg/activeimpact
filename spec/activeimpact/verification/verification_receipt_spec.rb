# frozen_string_literal: true

require "bundler"
require "json"
require "activeimpact/verification"
require_relative "../../support/repository"

RSpec.describe "verify receipts" do
  include_context "a Git project"

  def executable(path, commands)
    File.chmod(0o755, write(path, "#!/bin/sh\n#{commands}\n"))
  end

  def verify(*args, bundle: "echo rspec >> steps", env: {})
    executable("bin/bundle", bundle)
    Bundler.with_unbundled_env do
      cli("verify", *args, env: {"PATH" => "#{@root}/bin:#{ENV.fetch("PATH")}"}.merge(env))
    end
  end

  def receipt_in(directory)
    JSON.parse(File.read(File.join(directory, "receipt.json")))
  end

  it "records one preparation and one deduplicated system and unit run without process output" do
    system_spec = write("spec/system/cart_spec.rb")
    unit_spec = write("spec/models/item_spec.rb")
    model = write("app/models/item.rb", "class Item; end\n")
    commit
    File.write(system_spec, "describe Cart do; end\n")
    File.write(unit_spec, "describe Item do; end\n")
    File.write(model, "class Item; def run; true; end; end\n")
    executable("bin/quality", "echo quality >> steps")
    executable("bin/prepare", "echo prepared >> steps")
    bundle = "echo rspec >> steps; printf '%s\\n' \"$@\" >> steps; echo \"$SECRET_TOKEN\""

    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      output, error, status = verify("--receipt", File.join(directory, "receipt.json"), "--quality", "bin/quality",
        "--prepare", "bin/prepare", "--impact", bundle: bundle, env: {"SECRET_TOKEN" => "never-record-this"})
      evidence = receipt_in(directory)

      expect(status).to be_success, output + error
      reporter = File.expand_path("../../../lib/activeimpact/verification/rspec_execution_reporter.rb", __dir__)
      expect(File.readlines(File.join(@root, "steps"), chomp: true)).to eq([
        "quality", "prepared", "rspec", "exec", "rspec", "--require", reporter,
        "spec/models/item_spec.rb", "spec/system/cart_spec.rb"
      ])
      expect(evidence).to include("schema_version" => 4, "result" => "passed")
      expect(evidence.dig("identity", "status")).to eq("current")
      expect(evidence.dig("identity", "complete")).to be(true)
      expect(evidence.dig("targets", "count")).to eq(2)
      expect(evidence.dig("targets", "sha256")).to match(/\A[0-9a-f]{64}\z/)
      expect(evidence.dig("scope", "recommendation", "action")).to eq("manual_review")
      expect(evidence.dig("hooks", "quality")).to include("status" => "passed", "exit_status" => 0)
      expect(evidence.dig("hooks", "preparation")).to include("status" => "passed", "exit_status" => 0)
      expect(evidence.dig("rspec")).to include("status" => "passed", "exit_status" => 0)
      expect(evidence.dig("rspec", "execution")).to include("status" => "unavailable", "reason" => "missing")
      expect(File.read(File.join(directory, "receipt.json"))).not_to include(@root, "SECRET_TOKEN", "never-record-this")
      expect(output).to include("Ruby size check passed against")
      expect(output).to include("Recommendation: Review the listed inventory gaps and unsupported executable paths before relying on selected specs.")
    end
  end

  it "records size-policy failure and skips every execution hook" do
    source = write("lib/large.rb", "def large\n  true\nend\n")
    spec = write("spec/lib/large_spec.rb")
    commit
    File.write(source, "def large\n#{"line\n" * 16}end\n")
    File.write(spec, "describe Large do; end\n")

    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      _output, _error, status = verify("--receipt", File.join(directory, "receipt.json"))
      evidence = receipt_in(directory)

      expect(status.exitstatus).to eq(1)
      expect(evidence).to include("result" => "failed")
      expect(evidence.dig("size", "status")).to eq("failed")
      expect(evidence.dig("targets", "count")).to eq(1)
      expect(evidence.dig("rspec", "status")).to eq("skipped")
      expect(File).not_to exist(File.join(@root, "steps"))
    end
  end

  it "stops after quality failure and distinguishes it from an RSpec failure" do
    spec = write("spec/models/item_spec.rb")
    commit
    File.write(spec, "describe Item do; end\n")
    executable("bin/quality", "echo quality >> steps; exit 7")

    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      _output, _error, status = verify("--receipt", File.join(directory, "receipt.json"), "--quality", "bin/quality")
      evidence = receipt_in(directory)

      expect(status.exitstatus).to eq(7)
      expect(File.readlines(File.join(@root, "steps"), chomp: true)).to eq(["quality"])
      expect(evidence).to include("result" => "failed")
      expect(evidence.dig("hooks", "quality")).to include("status" => "failed", "exit_status" => 7)
      expect(evidence.dig("rspec", "status")).to eq("skipped")
    end

    executable("bin/quality", "echo quality >> steps")
    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      _output, _error, status = verify("--receipt", File.join(directory, "receipt.json"), "--quality", "bin/quality",
        bundle: "echo rspec >> steps; exit 9")
      evidence = receipt_in(directory)

      expect(status.exitstatus).to eq(9)
      expect(evidence.dig("hooks", "quality")).to include("status" => "passed", "exit_status" => 0)
      expect(evidence.dig("rspec")).to include("status" => "failed", "exit_status" => 9)
    end
  end

  it "records an empty plan as skipped and a moving target as stale" do
    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      _output, error, status = verify("--receipt", File.join(directory, "empty.json"))
      empty = JSON.parse(File.read(File.join(directory, "empty.json")))
      expect(status).to be_success, error
      expect(empty).to include("result" => "skipped")
      expect(empty.dig("rspec", "status")).to eq("skipped")
    end

    spec = write("spec/models/item_spec.rb")
    commit
    File.write(spec, "describe Item do; end\n")
    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      bundle = "printf '%s\\n' 'changed during test' > #{spec}; echo rspec >> steps"
      _output, error, status = verify("--receipt", File.join(directory, "stale.json"), bundle: bundle)
      stale = JSON.parse(File.read(File.join(directory, "stale.json")))
      expect(status.exitstatus).to eq(1), error
      expect(stale).to include("result" => "stale")
      expect(stale.dig("identity", "status")).to eq("stale")
      expect(stale.dig("rspec", "status")).to eq("passed")
    end
  end

  it "writes a failed receipt when preparation removes a selected target" do
    spec = write("spec/system/account_spec.rb")
    commit
    File.write(spec, "describe Account do; end\n")
    executable("bin/prepare", "echo prepared >> steps; rm spec/system/account_spec.rb")

    Dir.mktmpdir("activeimpact-receipt-") do |directory|
      _output, error, status = verify("--receipt", File.join(directory, "receipt.json"), "--prepare", "bin/prepare")
      evidence = receipt_in(directory)

      expect(status.exitstatus).to eq(1)
      expect(error).to include("no longer point to regular project spec files")
      expect(evidence).to include("result" => "failed")
      expect(evidence.dig("hooks", "preparation")).to include("status" => "passed")
      expect(evidence.dig("rspec", "status")).to eq("skipped")
      expect(File.readlines(File.join(@root, "steps"), chomp: true)).to eq(["prepared"])
    end
  end
end
