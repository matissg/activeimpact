# frozen_string_literal: true

require "json"
require "activeimpact/verification"
require_relative "../../support/repository"

RSpec.describe "RSpec receipt execution evidence" do
  include_context "a Git project"

  it "rejects nonstring target fields without treating Ruby keys as wire keys" do
    target = {"defined" => 1, "failed" => 0, "passed" => 1, "pending" => 0, "started" => 1, "sha256" => "a" * 64}
    target[:sha256] = target.delete("sha256")

    expect(ActiveImpact::Verification::RSpecExecutionEvidence.valid_target?(target)).to be(false)
  end

  def price_project(expectation: 2, examples: nil)
    write("lib/price.rb", "module Price; def self.v; 1; end; end\n")
    write("spec/price_spec.rb", examples || <<~SPEC)
      require_relative "../lib/price"
      RSpec.describe Price do
        it("checks the value") { expect(described_class.v).to eq(#{expectation}) }
      end
    SPEC
    @base = commit
    write("lib/price.rb", "module Price; def self.v; 2; end; end\n")
  end

  def receipt_path(directory)
    File.join(directory, "receipt.json")
  end

  def verify_receipt(path, env: {})
    cli("verify", "--base", @base, "--impact", "--receipt", path, env: env)
  end

  def assess_receipt(path, env: {})
    output, error, status = cli("evidence", "--base", @base, "--impact", "--receipt", path, "--json", env: env)
    expect([0, 2, 3]).to include(status.exitstatus), error
    JSON.parse(output)
  end

  def receipt(path)
    JSON.parse(File.read(path))
  end

  def bundle_path
    write("bin/bundle", "#!/bin/sh\nexit 0\n").tap { |path| File.chmod(0o755, path) }
  end

  def bundle_environment
    {"PATH" => "#{@root}/bin:#{ENV.fetch("PATH")}"}
  end

  def bundle_wrapper(after_run)
    path = write("bin/bundle", <<~SHELL)
      #!/bin/sh
      "#{Gem.bin_path("bundler", "bundle")}" "$@"
      runner_status=$?
      #{after_run}
      exit "$runner_status"
    SHELL
    File.chmod(0o755, path)
    bundle_environment
  end

  it "accepts a real passing run and stores only per-target execution counts" do
    price_project

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      output, error, status = verify_receipt(path)
      saved = receipt(path)
      execution = saved.dig("rspec", "execution")

      expect(status).to be_success, output + error
      expect(output).to include("1 example, 0 failures")
      expect(saved).to include("schema_version" => 2)
      expect(execution).to include("status" => "complete", "complete" => true, "dry_run" => false)
      expect(execution.fetch("targets")).to contain_exactly(
        include("defined" => 1, "started" => 1, "passed" => 1, "failed" => 0, "pending" => 0)
      )
      expect(File.read(path)).not_to include(@root, "spec/price_spec.rb", "Price", "checks the value")
      expect(assess_receipt(path)).to include("status" => "satisfied")
    end
  end

  it "rejects a real failing example with complete execution evidence" do
    price_project(expectation: 1)

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path)
      execution = receipt(path).dig("rspec", "execution")

      expect(status.exitstatus).to eq(1), error
      expect(execution.fetch("targets")).to contain_exactly(
        include("defined" => 1, "started" => 1, "passed" => 0, "failed" => 1)
      )
      assessment = assess_receipt(path)
      expect(assessment.dig("evidence", "receipt")).to include("status" => "rejected", "reason" => "receipt_not_passing")
    end
  end

  it "does not accept zero matches or a target with no examples" do
    price_project
    write(".rspec-local", "--tag smoke\n")

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path)
      execution = receipt(path).dig("rspec", "execution")

      expect(status).to be_success, error
      expect(execution.fetch("targets")).to contain_exactly(
        include("defined" => 0, "started" => 0, "passed" => 0)
      )
      expect(assess_receipt(path).dig("evidence", "receipt", "status")).to eq("insufficient")
    end

    price_project(examples: <<~SPEC)
      require_relative "../lib/price"
      RSpec.describe Price do
      end
    SPEC
    File.delete(File.join(@root, ".rspec-local"))

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path)
      expect(status).to be_success, error
      expect(receipt(path).dig("rspec", "execution", "targets")).to contain_exactly(
        include("defined" => 0, "started" => 0)
      )
      expect(assess_receipt(path).dig("evidence", "receipt", "status")).to eq("insufficient")
    end
  end

  it "detects partial filtering independently for each of two selected targets" do
    write("lib/price.rb", "module Price; def self.v; 1; end; end\n")
    write("lib/tax.rb", "module Tax; def self.v; 1; end; end\n")
    write("spec/price_spec.rb", <<~SPEC)
      require_relative "../lib/price"
      RSpec.describe Price do
        it("selected", :smoke) { expect(described_class.v).to eq(2) }
        it("filtered") { expect(described_class.v).to eq(2) }
      end
    SPEC
    write("spec/tax_spec.rb", <<~SPEC)
      require_relative "../lib/tax"
      RSpec.describe Tax do
        it("selected", :smoke) { expect(described_class.v).to eq(2) }
        it("filtered") { expect(described_class.v).to eq(2) }
      end
    SPEC
    @base = commit
    write("lib/price.rb", "module Price; def self.v; 2; end; end\n")
    write("lib/tax.rb", "module Tax; def self.v; 2; end; end\n")
    write(".rspec-local", "--tag smoke\n")

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path)
      targets = receipt(path).dig("rspec", "execution", "targets")

      expect(status).to be_success, error
      expect(targets.size).to eq(2)
      expect(targets).to all(include("defined" => 2, "started" => 1, "passed" => 1))
      expect(assess_receipt(path).dig("evidence", "receipt", "status")).to eq("insufficient")
    end
  end

  it "accepts a target with both passing and pending examples" do
    price_project(examples: <<~SPEC)
      require_relative "../lib/price"
      RSpec.describe Price do
        it("passes") { expect(described_class.v).to eq(2) }
        it("is pending") { pending "not ready"; expect(true).to eq(false) }
      end
    SPEC

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      output, error, status = verify_receipt(path)
      target = receipt(path).dig("rspec", "execution", "targets").first

      expect(status).to be_success, output + error
      expect(target).to include("defined" => 2, "started" => 2, "passed" => 1, "pending" => 1, "failed" => 0)
      expect(assess_receipt(path)).to include("status" => "satisfied")
    end
  end

  it "leaves pending-only and skipped targets insufficient" do
    price_project(examples: <<~SPEC)
      require_relative "../lib/price"
      RSpec.describe Price do
        it("is pending") { pending "not ready"; expect(true).to eq(false) }
        it("is skipped") { skip "not ready" }
      end
    SPEC

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path)
      target = receipt(path).dig("rspec", "execution", "targets").first

      expect(status).to be_success, error
      expect(target).to include("defined" => 2, "started" => 2, "passed" => 0, "pending" => 2)
      expect(assess_receipt(path).dig("evidence", "receipt", "status")).to eq("insufficient")
    end
  end

  it "records dry-run mode even when RSpec reports passed examples" do
    price_project(expectation: 1)

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path, env: {"SPEC_OPTS" => "--dry-run"})
      execution = receipt(path).dig("rspec", "execution")

      expect(status).to be_success, error
      expect(execution).to include("dry_run" => true)
      expect(execution.dig("targets", 0)).to include("passed" => 1)
      expect(assess_receipt(path, env: {"SPEC_OPTS" => nil}).dig("evidence", "receipt", "status")).to eq("insufficient")
    end
  end

  it "keeps interrupted runs insufficient when the reporter cannot close" do
    price_project
    write("spec/price_spec.rb", <<~SPEC)
      require_relative "../lib/price"
      RSpec.describe Price do
        it("is interrupted") { Process.kill("TERM", Process.pid) }
      end
    SPEC

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, _error, status = verify_receipt(path)
      saved = receipt(path)

      expect(status.exitstatus).to eq(143)
      expect(saved).to include("result" => "interrupted")
      expect(saved.dig("rspec", "execution", "targets", 0)).to include("started" => 1, "passed" => 0)
      expect(assess_receipt(path).dig("evidence", "receipt", "status")).to eq("insufficient")
    end
  end

  it "does not accept a no-op runner that exits successfully" do
    price_project
    bundle_path

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path, env: bundle_environment)

      expect(status).to be_success, error
      expect(receipt(path).dig("rspec", "execution")).to include("status" => "unavailable", "reason" => "missing")
      expect(assess_receipt(path).dig("evidence", "receipt", "status")).to eq("insufficient")
    end
  end

  it "does not treat a setup failure as proof of a failing selected example" do
    price_project
    write("spec/price_spec.rb", 'raise "setup failed"')

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, _error, status = verify_receipt(path)
      saved = receipt(path)

      expect(status.exitstatus).to eq(1)
      expect(saved.dig("rspec", "execution", "targets", 0)).to include("defined" => 0, "started" => 0)
      expect(assess_receipt(path).dig("evidence", "receipt", "status")).to eq("insufficient")
    end
  end

  it "marks receipts stale after same-size changes to a selected spec" do
    price_project

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path)
      expect(status).to be_success, error
      before = File.size(File.join(@root, "spec/price_spec.rb"))
      write("spec/price_spec.rb", File.read(File.join(@root, "spec/price_spec.rb")).sub("eq(2)", "eq(3)"))
      expect(File.size(File.join(@root, "spec/price_spec.rb"))).to eq(before)
      expect(assess_receipt(path).fetch("reason_codes")).to include("stale_receipt")
    end
  end

  it "treats missing or malformed execution side channels as insufficient" do
    price_project

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path, env: bundle_wrapper('rm -f "$ACTIVEIMPACT_RSPEC_EVIDENCE_PATH"'))
      expect(status).to be_success, error
      expect(receipt(path).dig("rspec", "execution")).to include("reason" => "missing")
      expect(assess_receipt(path).dig("evidence", "receipt", "status")).to eq("insufficient")
    end

    price_project
    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      _output, error, status = verify_receipt(path, env: bundle_wrapper(%q(printf '{"status":"failed","status":"complete"}' > "$ACTIVEIMPACT_RSPEC_EVIDENCE_PATH")))
      expect(status).to be_success, error
      expect(receipt(path).dig("rspec", "execution")).to include("reason" => "malformed")
      expect(assess_receipt(path).dig("evidence", "receipt", "status")).to eq("insufficient")
    end
  end

  it "attributes valid shared examples to their including spec file" do
    write("lib/price.rb", "module Price; def self.v; 1; end; end\n")
    write("spec/support/shared_examples.rb", <<~SPEC)
      RSpec.shared_examples "a current price" do
        it("matches") { expect(Price.v).to eq(2) }
      end
    SPEC
    write("spec/price_spec.rb", <<~SPEC)
      require_relative "../lib/price"
      require_relative "support/shared_examples"
      RSpec.describe Price do
        it_behaves_like "a current price"
      end
    SPEC
    @base = commit
    write("lib/price.rb", "module Price; def self.v; 2; end; end\n")

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      path = receipt_path(directory)
      output, error, status = verify_receipt(path)
      target = receipt(path).dig("rspec", "execution", "targets").first

      expect(status).to be_success, output + error
      expect(target).to include("defined" => 1, "started" => 1, "passed" => 1)
      expect(assess_receipt(path)).to include("status" => "satisfied")
    end
  end

  it "reads legacy receipts but never treats them as sufficient execution evidence" do
    price_project

    Dir.mktmpdir("activeimpact-rspec-evidence-") do |directory|
      current = receipt_path(directory)
      _output, error, status = verify_receipt(current)
      expect(status).to be_success, error
      legacy = receipt(current)
      legacy["schema_version"] = 1
      legacy["rspec"] = legacy["rspec"].except("execution").merge("example_count" => nil)
      path = File.join(directory, "legacy.json")
      File.write(path, JSON.generate(legacy))

      assessment = assess_receipt(path)
      expect(assessment.dig("evidence", "receipt")).to include(
        "status" => "insufficient", "reason" => "execution_proof_unavailable"
      )
    end
  end
end
