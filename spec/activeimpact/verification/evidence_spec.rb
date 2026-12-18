# frozen_string_literal: true

require "bundler"
require "json"
require "shellwords"
require "activeimpact/verification"
require "activeimpact/changes"
require "activeimpact/policy"
require "activeimpact/size_check"
require "activeimpact/verification/spec_plan"
require "activeimpact/verification/scope"
require_relative "../../support/repository"

RSpec.describe "verification evidence" do
  include_context "a Git project"

  def add_items(count)
    count.times do |index|
      write("app/models/item_#{index}.rb", "class Item#{index}; end\n")
      write("spec/models/item_#{index}_spec.rb", <<~SPEC)
        require_relative "../../app/models/item_#{index}"
        RSpec.describe Item#{index} do
          it { expect(described_class.new.call).to be(true) }
        end
      SPEC
    end
    commit
  end

  def change_items(count)
    count.times do |index|
      write("app/models/item_#{index}.rb", "class Item#{index}; def call; true; end; end\n")
      write("spec/models/item_#{index}_spec.rb", <<~SPEC)
        require_relative "../../app/models/item_#{index}"
        RSpec.describe Item#{index} do
          it { expect(described_class.new.call).to be(true) }
        end
      SPEC
    end
  end

  def verify_receipt(path, quality: nil, coverage: false)
    arguments = ["verify", "--base", @base, "--receipt", path]
    arguments.concat(["--quality", quality]) if quality
    arguments << "--coverage" if coverage
    cli(*arguments, env: {"BUNDLE_GEMFILE" => Bundler.default_gemfile.to_s})
  end

  def assess(path, quality: nil, coverage: false)
    arguments = ["evidence", "--base", @base, "--receipt", path, "--json"]
    arguments.concat(["--quality", quality]) if quality
    arguments << "--coverage" if coverage
    output, error, status = cli(*arguments)
    expect([0, 2, 3]).to include(status.exitstatus), error
    JSON.parse(output)
  end

  def assess_with_host(adapter:, receipt_path: nil)
    changes = ActiveImpact::Changes.new(root: @root, base: @base)
    plan = ActiveImpact::Verification::SpecPlan.new(root: @root, paths: changes.paths)
    scope = ActiveImpact::Verification::Scope.new(root: @root, paths: changes.paths,
      previous_paths: changes.previous_paths, previous_options: changes.previous_rspec_options)
    policy = ActiveImpact::Policy.new(changes)
    limits = policy.effective_limits({})
    size = {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
            source: "worktree", limits: limits, uncertain_references: policy.uncertain_references,
            status: ActiveImpact::SizeCheck.new(changes, **limits).violations.empty? ? "passed" : "failed"}
    ActiveImpact::Verification::Evidence.new(changes: changes, plan: plan, scope: scope, size: size,
      fingerprint_policy: size, receipt_path: receipt_path, trusted_host_adapter: adapter).to_h
  end

  def host_adapter(status: "passed", input_digest: nil, requests: nil)
    adapter_class = Class.new(ActiveImpact::Verification::TrustedHostAdapter) do
      define_method(:initialize) { |result| @result = result }
      define_method(:evidence_for) do |request|
        @requests << request if @requests
        @result.call(request)
      end
    end
    adapter_class.new(lambda do |request|
      ActiveImpact::Verification::HostEvidence.new("full", status, true, request.base, request.head,
        input_digest || request.inputs_digest, request.content_digest, request.analyzer_version,
        request.eligible_spec_count)
    end).tap { |adapter| adapter.instance_variable_set(:@requests, requests) }
  end

  it "uses the existing near-full recommendation at 19, below 80 percent, and exactly 80 percent" do
    add_items(19)
    @base = git("rev-parse", "HEAD")
    change_items(19)
    Dir.mktmpdir("activeimpact-evidence-") do |directory|
      _output, error, status = verify_receipt(File.join(directory, "nineteen.json"))
      expect(status).to be_success, error
      result = assess(File.join(directory, "nineteen.json"))
      expect(result).to include("status" => "satisfied")
      expect(result.dig("recommendation", "action")).to eq("selected_targets")

      git("checkout", "--", ".")
      write("app/models/item_19.rb", "class Item19; end\n")
      write("spec/models/item_19_spec.rb", "RSpec.describe \"Item19\" do; end\n")
      @base = commit
      change_items(15)
      _output, error, status = verify_receipt(File.join(directory, "below.json"))
      expect(status).to be_success, error
      below = assess(File.join(directory, "below.json"))
      expect(below.dig("recommendation", "action")).to eq("selected_targets")
      expect(below).to include("status" => "satisfied")

      git("checkout", "--", ".")
      change_items(16)
      _output, error, status = verify_receipt(File.join(directory, "exactly.json"))
      expect(status).to be_success, error
      exactly = assess(File.join(directory, "exactly.json"))
      expect(exactly.dig("recommendation", "action")).to eq("full_suite")
      expect(exactly).to include("status" => "missing", "next_safe_action" => "run_full_suite")
      full = assess_with_host(adapter: host_adapter)
      expect(full).to include(status: "satisfied", coverage: "full_suite")
    end
  end

  it "requires broader evidence for shared setup even when verify skipped an empty plan" do
    @base = git("rev-parse", "HEAD")
    write(".rspec", "--format progress\n")
    Dir.mktmpdir("activeimpact-evidence-") do |directory|
      receipt = File.join(directory, "empty.json")
      _output, error, status = verify_receipt(receipt)
      expect(status).to be_success, error
      result = assess(receipt)

      expect(result).to include("status" => "missing", "next_safe_action" => "run_full_suite")
      expect(result.fetch("recommendation")).to eq(
        "action" => "full_suite", "reason_codes" => %w[shared_setup no_targets]
      )
      expect(result.fetch("unsupported")).to include(".rspec")
    end
  end

  it "keeps the full suite obligation after passing focused receipts in both modes for a changed factory" do
    factory = "spec/factories/nested/order.rb"
    direct = "spec/direct_spec.rb"
    spec = "RSpec.describe('direct') { it { expect(true).to eq(true) } }\n"
    write(factory, "def amount = 9\n")
    write(direct, spec)
    base = commit
    write(factory, "def amount = 10\n")
    write(direct, spec + "# isolated passing edit\n")
    recommendation = {"action" => "full_suite", "reason_codes" => ["shared_setup"]}

    Dir.mktmpdir do |directory|
      %w[plan impact].each do |command|
        output, error, status = cli(command, "--base", base, "--json")
        expect(status).to be_success, error
        expect(JSON.parse(output)).to include("targets" => [direct], "recommendation" => recommendation)
        output, error, status = cli(command, "--base", base, "--json", "--summary")
        expect(status).to be_success, error
        expect(JSON.parse(output)).to include("selected_count" => 1, "recommendation" => recommendation)

        receipt = File.join(directory, "#{command}.json")
        options = ["--base", base, "--receipt", receipt]
        options << "--impact" if command == "impact"
        output, error, status = cli("verify", *options)
        expect(status).to be_success, error
        expect(output).to include("Run the full RSpec suite.")
        output, error, status = cli("evidence", *options, "--json")
        expect(status.exitstatus).to eq(2), error
        result = JSON.parse(output)
        expect(result).to include("status" => "missing", "reason_codes" => ["full_suite_required"],
          "next_safe_action" => "run_full_suite", "recommendation" => recommendation)
        expect(result.dig("evidence", "receipt")).to include("reason" => "full_suite_required", "rspec_status" => "passed")
      end
    end
  end

  it "shows malformed offline CI input without allowing it to satisfy verification" do
    add_items(1)
    @base = git("rev-parse", "HEAD")
    change_items(1)
    Dir.mktmpdir("activeimpact-ci-report-") do |directory|
      path = File.join(directory, "report.json")
      File.write(path, '{"schema_version":1}')
      output, _error, status = cli("evidence", "--base", @base, "--ci-report", path, "--json")
      result = JSON.parse(output)

      expect(status.exitstatus).to eq(2)
      expect(result.dig("evidence", "ci_report")).to include("status" => "invalid", "authenticated" => false)
      expect(result.fetch("status")).not_to eq("satisfied")
    end
  end

  it "shows a matching green CI report but still requires authenticated full-suite evidence" do
    add_items(1)
    @base = git("rev-parse", "HEAD")
    change_items(1)
    git("remote", "add", "origin", "https://github.com/example/sample.git")
    changes = ActiveImpact::Changes.new(root: @root, base: @base)
    plan = ActiveImpact::Verification::SpecPlan.new(root: @root, paths: changes.paths)
    policy = ActiveImpact::Policy.new(changes)
    limits = policy.effective_limits({})
    size = {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
            source: "worktree", limits: limits, uncertain_references: policy.uncertain_references, status: "passed"}
    observation = ActiveImpact::Verification::WorktreeFingerprint.new(changes, targets: plan.targets,
      options: {coverage: false, impact: false}, policy: size).capture
    provenance = {base: changes.base, head: observation.head, tested_commit: observation.head,
                  inputs_digest: observation.inputs_digest, content_digest: observation.content_digest,
                  analyzer_version: ActiveImpact::VERSION, repository_digest: changes.repository_digest,
                  policy_digest: Digest::SHA256.hexdigest(JSON.generate(size.slice(:path, :source_digest, :limits))),
                  eligible_spec_count: plan.eligible_spec_count}

    Dir.mktmpdir("activeimpact-matched-ci-") do |directory|
      report_path = write_matching_ci_report(directory, provenance)
      scope = ActiveImpact::Verification::Scope.new(root: @root, paths: changes.paths,
        previous_paths: changes.previous_paths, previous_options: changes.previous_rspec_options,
        layout: changes.layout, targets: plan.targets)
      result = ActiveImpact::Verification::Evidence.new(changes: changes, plan: plan, scope: scope,
        size: size, fingerprint_policy: size, ci_report_path: report_path).to_h

      expect(result.dig(:evidence, :ci_report)).to include(status: "matched", authenticated: false, passed: true)
      expect(result[:status]).not_to eq("satisfied")
      expect(result[:next_safe_action]).to eq("run_selected_targets")
    end
  end

  def write_matching_ci_report(directory, provenance)
    File.write(File.join(directory, "tests.xml"), "<testsuites name=\"full\"><testsuite name=\"full\" tests=\"1\" failures=\"0\"><testcase classname=\"Item\" name=\"call\"/></testsuite></testsuites>")
    execution = {"check" => "full-rspec", "shard" => "full", "suite" => "full", "attempt" => 1,
                 "conclusion" => "success", "counts" => {"examples" => 1, "failures" => 0, "errors" => 0,
                                                         "unattributed_errors" => 0, "skipped" => 0, "retries" => 0, "retry_failures" => 0,
                                                         "retry_errors" => 0}, "junit" => "tests.xml"}
    manifest = {"schema_version" => 1,
                "provenance" => provenance.transform_keys(&:to_s).merge("run_kind" => "head", "run_id" => "matched-run",
                  "attempt" => 1, "suite" => "full"), "provider" => {"status" => "completed", "conclusion" => "success"},
                "expected" => {"checks" => ["full-rspec"], "shards" => ["full"]},
                "checks" => [{"id" => "full-rspec", "kind" => "tests", "conclusion" => "success"}],
                "executions" => [execution], "coverage" => nil}
    path = File.join(directory, "report.json")
    File.write(path, JSON.generate(manifest))
    path
  end

  it "keeps an unmapped source visible after selected specs pass" do
    write("app/models/item.rb", "class Item; end\n")
    write("spec/models/item_spec.rb", <<~SPEC)
      require_relative "../../app/models/item"
      RSpec.describe Item do
        it { expect(described_class.new.call).to be(true) }
      end
    SPEC
    @base = commit
    write("app/models/item.rb", "class Item; def call; true; end; end\n")
    write("app/services/orphan.rb", "class Orphan; def call; true; end; end\n")

    Dir.mktmpdir("activeimpact-evidence-") do |directory|
      receipt = File.join(directory, "selected.json")
      _output, error, status = verify_receipt(receipt)
      expect(status).to be_success, error
      result = assess(receipt)

      expect(result).to include("status" => "review_required")
      expect(result.fetch("unmapped")).to include("app/services/orphan.rb")
      expect(result.fetch("coverage")).to eq("selected_targets")
    end
  end

  it "accepts a complete trusted full run for a selected subset and rejects unrelated host inputs" do
    write("app/models/item.rb", "class Item; end\n")
    write("spec/models/item_spec.rb", "RSpec.describe \"Item\" do; end\n")
    @base = commit
    write("app/models/item.rb", "class Item; def call; true; end; end\n")

    requests = []
    result = assess_with_host(adapter: host_adapter(requests: requests))
    expect(result).to include(status: "satisfied", coverage: "full_suite")
    expect(result.dig(:recommendation, :action)).to eq("selected_targets")
    expect(requests.first.required_suite).to eq("full")

    unrelated = assess_with_host(adapter: host_adapter(input_digest: "0" * 64))
    expect(unrelated).to include(status: "rejected")
    expect(unrelated.fetch(:reason_codes)).to include("unrelated_host_evidence")
  end

  it "rejects malformed, stale, and unrelated receipts" do
    write("app/models/item.rb", "class Item; end\n")
    write("spec/models/item_spec.rb", "RSpec.describe \"Item\" do; end\n")
    @base = commit
    write("app/models/item.rb", "class Item; def call; true; end; end\n")

    Dir.mktmpdir("activeimpact-evidence-") do |directory|
      receipt = File.join(directory, "valid.json")
      _output, error, status = verify_receipt(receipt)
      expect(status).to be_success, error
      malformed = File.join(directory, "malformed.json")
      File.write(malformed, "{\"result\":\"passed\",\"result\":\"failed\"}")
      expect(assess(malformed).fetch("reason_codes")).to include("malformed_receipt")

      wrong_shape = JSON.parse(File.read(receipt))
      wrong_shape["rspec"] = nil
      wrong_shape_path = File.join(directory, "wrong-shape.json")
      File.write(wrong_shape_path, JSON.generate(wrong_shape))
      expect(assess(wrong_shape_path).fetch("reason_codes")).to include("malformed_receipt")

      partial = JSON.parse(File.read(receipt))
      partial["identity"]["finish_complete"] = false
      partial_path = File.join(directory, "partial.json")
      File.write(partial_path, JSON.generate(partial))
      expect(assess(partial_path).fetch("reason_codes")).to include("partial_receipt")

      unrelated = JSON.parse(File.read(receipt))
      unrelated["targets"]["sha256"] = "0" * 64
      unrelated_path = File.join(directory, "unrelated.json")
      File.write(unrelated_path, JSON.generate(unrelated))
      expect(assess(unrelated_path).fetch("reason_codes")).to include("unrelated_receipt")

      write("app/models/item.rb", "class Item; def call; false; end; end\n")
      expect(assess(receipt).fetch("reason_codes")).to include("stale_receipt")
      stale_and_failed = assess_with_host(receipt_path: receipt, adapter: host_adapter(status: "failed"))
      expect(stale_and_failed.fetch(:reason_codes)).to include("stale_receipt")
      expect(stale_and_failed.fetch(:reason_codes)).not_to include("conflicting_evidence")
    end
  end

  it "rejects linked and oversized receipt files" do
    write("app/models/item.rb", "class Item; end\n")
    write("spec/models/item_spec.rb", "RSpec.describe \"Item\" do; end\n")
    @base = commit
    write("app/models/item.rb", "class Item; def call; true; end; end\n")

    Dir.mktmpdir("activeimpact-evidence-") do |directory|
      receipt = File.join(directory, "valid.json")
      _output, error, status = verify_receipt(receipt)
      expect(status).to be_success, error

      linked = File.join(directory, "linked.json")
      File.symlink(receipt, linked)
      expect(assess(linked).fetch("reason_codes")).to include("malformed_receipt")

      oversized = File.join(directory, "oversized.json")
      File.write(oversized, "x" * 65_537)
      expect(assess(oversized).fetch("reason_codes")).to include("malformed_receipt")
    end
  end

  it "rejects conflicting selected and full-suite results" do
    write("app/models/item.rb", "class Item; end\n")
    write("spec/models/item_spec.rb", <<~SPEC)
      require_relative "../../app/models/item"
      RSpec.describe Item do
        it { expect(described_class.new.call).to be(true) }
      end
    SPEC
    @base = commit
    write("app/models/item.rb", "class Item; def call; true; end; end\n")

    Dir.mktmpdir("activeimpact-evidence-") do |directory|
      receipt = File.join(directory, "selected.json")
      _output, error, status = verify_receipt(receipt)
      expect(status).to be_success, error
      result = assess_with_host(receipt_path: receipt, adapter: host_adapter(status: "failed"))
      expect(result).to include(status: "rejected")
      expect(result.fetch(:reason_codes)).to include("conflicting_evidence")
    end
  end

  it "matches hook fingerprints without executing hook commands during assessment" do
    write("app/models/item.rb", "class Item; end\n")
    write("spec/models/item_spec.rb", "RSpec.describe \"Item\" do; end\n")
    @base = commit
    write("app/models/item.rb", "class Item; def call; true; end; end\n")

    Dir.mktmpdir("activeimpact-evidence-") do |directory|
      quality = File.join(File.realpath(directory), "quality")
      marker = File.join(directory, "ran")
      write_hook(quality, "echo quality >> #{marker.shellescape}")
      receipt = File.join(directory, "hooked.json")
      _output, error, status = verify_receipt(receipt, quality: quality, coverage: true)
      expect(status).to be_success, error
      expect(File).to exist(marker)
      expect(assess(receipt).fetch("reason_codes")).to include("stale_receipt")

      File.delete(marker)
      write_hook(quality, "echo changed >> #{marker.shellescape}")
      result = assess(receipt, quality: quality, coverage: true)

      expect(result.fetch("reason_codes")).to include("stale_receipt")
      expect(File).not_to exist(marker)
    end
  end

  def write_hook(path, command)
    File.write(path, "#!/bin/sh\n#{command}\n")
    File.chmod(0o755, path)
  end

  def git(*args)
    output, error, status = Open3.capture3("git", *args, chdir: @root)
    raise error unless status.success?
    output.strip
  end
end
