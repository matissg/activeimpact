# frozen_string_literal: true

require_relative "../../support/repository"
require "json"
require "stringio"
require "activeimpact/audit"
require "activeimpact/cli"

RSpec.describe "activeimpact review" do
  include_context "a Git project"

  it "shows help without returning an invalid process status" do
    output, error, status = cli("review", "--help")

    expect(status.exitstatus).to eq(0), error
    expect(output).to include("Usage: activeimpact review")
    flags = %w[--base --json --summary --method-limit --type-limit --policy --trusted-policy]
    expect(flags.map { |flag| output.index(flag) }).to eq(flags.map { |flag| output.index(flag) }.sort)
  end

  def method_source(lines)
    "class Example\n  def work\n" + ("    true\n" * lines) + "  end\nend\n"
  end

  def class_source(lines, name: "Account")
    "class #{name}\n" + (0...lines).map { |index| "  attr_reader :field_#{index}\n" }.join + "end\n"
  end

  def policy_source(limit = 10)
    "version: 1\nlimits:\n  method: #{limit}\n  type: 150\nuncertain_references: advisory\n"
  end

  def review(base, *options)
    output, error, status = cli("review", "--base", base, "--json", *options)
    [output.empty? ? nil : JSON.parse(output), error, status, output]
  end

  it "distinguishes exact limits, existing debt and later growth" do
    write(".activeimpact.yml", policy_source)
    write("lib/example.rb", method_source(10))
    write("spec/example_spec.rb")
    base = commit
    write("lib/example.rb", method_source(10) + "# comment only\n")

    report, error, status = review(base, "--trusted-policy")
    expect(status.exitstatus).to eq(0), error
    expect(report).to include("result" => "clean", "complete" => true, "exit_code" => 0)
    expect(report.dig("worktree", "status")).to eq("current")
    expect(report.dig("worktree", "content_digest")).to match(/\A[0-9a-f]{64}\z/)
    expect(report.dig("worktree", "inputs_digest")).to match(/\A[0-9a-f]{64}\z/)
    expect(report.to_s).not_to include(@root, "class Example")
    expect(report.dig("verification", "executed")).to be(false)
    expect(report.dig("verification", "selected_targets")).to eq(1)
    expect(report.dig("recommendation", "action")).to eq("selected_targets")
    expect(report.dig("corrective_feedback", "actions", 0, "reason")).to eq("missing_verification")

    write("lib/example.rb", method_source(12))
    report, error, status = review(base, "--trusted-policy")
    expect(status.exitstatus).to eq(3), error
    expect(report).to include("result" => "policy_failure")
    expect(report.dig("findings", 0, "code")).to eq("size_growth")

    base = commit
    write("lib/example.rb", method_source(12) + "# comment only\n")
    report, error, status = review(base, "--trusted-policy")
    expect(status.exitstatus).to eq(0), error
    expect(report.dig("findings", 0)).to include("code" => "existing_size_debt", "severity" => "info")

    write("lib/example.rb", method_source(13))
    report, error, status = review(base, "--trusted-policy")
    expect(status.exitstatus).to eq(3), error
    expect(report.dig("findings", 0, "code")).to eq("size_growth")
  end

  it "reports proportionate size deltas for oversized definitions" do
    write(".activeimpact.yml", policy_source)
    path = "app/models/account.rb"
    write(path, class_source(160))
    write("spec/models/account_spec.rb")
    base = commit

    write(path, class_source(161))
    report, error, status = review(base, "--trusted-policy")
    expect(status.exitstatus).to eq(3), error
    growth = report.fetch("findings").find { |finding| finding.fetch("code") == "size_growth" }
    expect(growth.fetch("evidence")).to include("previous_size" => 160, "current_size" => 161,
      "signed_change" => 1, "previous_limit" => 150, "limit" => 150, "allowed" => 160,
      "previous_excess" => 10, "existing_debt" => true, "required_reduction" => 1,
      "change_status" => "growth_of_existing_debt")
    action = report.dig("corrective_feedback", "actions").find { |row| row.fetch("reason") == "size_growth" }
    expect(action.fetch("instruction")).to eq("Remove the added lines or reduce this definition to its allowed size.")
    expect(action.dig("evidence", "allowed")).to eq(160)

    write(path, class_source(160) + "# changed comment\n")
    report, error, status = review(base, "--trusted-policy")
    expect(status.exitstatus).to eq(0), error
    expect(report.fetch("findings").find { |finding| finding.fetch("code") == "existing_size_debt" }
      .dig("evidence", "change_status")).to eq("unchanged")

    write(path, class_source(159))
    report, error, status = review(base, "--trusted-policy")
    expect(status.exitstatus).to eq(0), error
    improvement = report.fetch("findings").find { |finding| finding.fetch("code") == "existing_size_debt" }
    expect(improvement.dig("evidence", "change_status")).to eq("improved")
    improved_action = report.dig("corrective_feedback", "actions").find { |row| row.fetch("reason") == "existing_size_debt" }
    expect(improved_action.fetch("instruction")).to include("no size correction is required")

    write(path, class_source(150))
    report, error, status = review(base, "--trusted-policy")
    expect(status.exitstatus).to eq(0), error
    resolved = report.fetch("findings").find { |finding| finding.fetch("code") == "existing_size_debt" }
    expect(resolved.dig("evidence", "change_status")).to eq("resolved")
  end

  it "separates first crossings and policy limit changes from measured growth" do
    write(".activeimpact.yml", policy_source)
    path = "app/models/account.rb"
    write(path, class_source(149))
    write("spec/models/account_spec.rb")
    base = commit
    write(path, class_source(151))

    report, error, status = review(base, "--trusted-policy")
    expect(status.exitstatus).to eq(3), error
    first_crossing = report.fetch("findings").find { |finding| finding.fetch("code") == "size_growth" }
    expect(first_crossing.fetch("evidence")).to include("previous_size" => 149, "current_size" => 151,
      "signed_change" => 2, "previous_excess" => 0, "allowed" => 150,
      "required_reduction" => 1, "change_status" => "first_crossing")

    write(path, class_source(145))
    base = commit
    write(".activeimpact.yml", policy_source.sub("type: 150", "type: 140"))
    write(path, class_source(145) + "# policy changed\n")
    report, error, status = review(base)
    expect(status.exitstatus).to eq(0), error
    limit_change = report.fetch("findings").find { |finding| finding.fetch("code") == "existing_size_debt" }
    expect(limit_change.fetch("evidence")).to include("previous_size" => 145, "current_size" => 145,
      "signed_change" => 0, "previous_limit" => 150, "limit" => 140, "allowed" => 145,
      "required_reduction" => 0, "change_status" => "limit_changed")
  end

  it "requires review when duplicate definitions make the size baseline ambiguous" do
    write(".activeimpact.yml", policy_source)
    path = "app/models/account.rb"
    write(path, class_source(160) + class_source(160))
    write("spec/models/account_spec.rb")
    base = commit
    write(path, "# moved definition\n" + class_source(161))

    report, error, status = review(base, "--trusted-policy")

    expect(status.exitstatus).to eq(2), error
    expect(report.fetch("result")).to eq("review_required")
    ambiguous = report.fetch("findings").select do |finding|
      finding.dig("evidence", "change_status") == "ambiguous_baseline"
    end
    expect(ambiguous).not_to be_empty
    expect(ambiguous.all? { |finding| finding.fetch("severity") == "advisory" }).to be(true)
    expect(ambiguous.all? { |finding| finding.dig("evidence", "allowed").nil? }).to be(true)
    expect(ambiguous.all? { |finding| finding.dig("evidence", "required_reduction").nil? }).to be(true)
    action = report.dig("corrective_feedback", "actions").find do |item|
      item.fetch("reason") == "existing_size_debt"
    end
    expect(action.fetch("instruction")).to include("multiple matching definitions")
  end

  it "preserves the allowance for a renamed oversized definition" do
    write(".activeimpact.yml", policy_source)
    previous_source = method_source(12)
    write("lib/old.rb", previous_source)
    write("spec/old_spec.rb")
    base = commit
    git("mv", "lib/old.rb", "lib/new.rb")
    write("lib/new.rb", previous_source + "# moved content\n")
    write("spec/new_spec.rb")
    baseline_parse_count = 0
    allow(Prism).to receive(:parse).and_wrap_original do |original, source, **options|
      baseline_parse_count += 1 if source == previous_source
      original.call(source, **options)
    end

    output = StringIO.new
    allow($stdout).to receive(:puts) { |value| output.puts(value) }
    result = nil
    Dir.chdir(@root) do
      result = ActiveImpact::CLI.new.run(["review", "--base", base, "--json", "--trusted-policy"])
    end
    report = JSON.parse(output.string)

    expect(result).to eq(0)
    expect(report.dig("findings", 0)).to include("code" => "existing_size_debt", "severity" => "info")
    expect(report.dig("findings", 0, "location", "path")).to eq("lib/new.rb")
    expect(baseline_parse_count).to eq(1)
  end

  it "keeps dynamic references, duplicate bodies and unmapped sources advisory" do
    write("lib/existing_dynamic.rb", "class Existing; def self.load; Object.const_get('Existing'); end; end\n")
    body = <<~SOURCE
      class Example
        def run
          first
          second
          third
        end
      end
    SOURCE
    write("lib/existing_duplicate.rb", body)
    commit
    base = git("rev-parse", "HEAD")
    write("lib/one.rb", body)
    write("lib/two.rb", body.sub("Example", "OtherExample"))
    write("spec/one_spec.rb")
    write("spec/two_spec.rb")
    write("lib/dynamic.rb", "class Dynamic; def self.load; Object.const_get('private-marker instruction'); end; end\n")
    write("spec/dynamic_spec.rb")
    6.times { |index| write("app/models/unmapped_#{index}.rb", "class Unmapped#{index}; end\n") }

    full, error, status, full_output = review(base)
    expect(status.exitstatus).to eq(2), error + full.to_s
    expect(full.fetch("result")).to eq("review_required")
    expect(full.fetch("findings").map { |finding| finding.fetch("code") }).to include(
      "duplicate_method_body", "dynamic_reference", "unmapped_source"
    )
    dynamic_paths = full.fetch("findings").select { |finding| finding.fetch("code") == "dynamic_reference" }
      .map { |finding| finding.dig("location", "path") }
    expect(dynamic_paths).to eq(["lib/dynamic.rb"])
    duplicate = full.fetch("findings").find { |finding| finding.fetch("code") == "duplicate_method_body" }
    expect(duplicate.dig("location", "path")).to eq("lib/one.rb")
    expect(duplicate.fetch("evidence")).to include("previous_occurrences" => 0, "current_occurrences" => 3,
      "change_status" => "no_comparable_baseline"), error
    expect(duplicate).to include("evidence_basis" => "static_duplicate_comparison", "confidence" => "low")
    expect(full.fetch("findings").all? { |finding| finding.fetch("severity") == "advisory" }).to be(true)
    expect(full.inspect).not_to include("private-marker instruction")
    dynamic = full.fetch("findings").find { |finding| finding.fetch("code") == "dynamic_reference" }
    expect(dynamic.fetch("evidence")).to include("current_occurrences" => 1, "change_status" => "introduced")
    expect(dynamic.fetch("evidence_basis")).to eq("unresolved_static_reference")

    summary, error, status, output = review(base, "--summary")
    expect(status.exitstatus).to eq(2), error
    expect(summary.fetch("findings")).to include("total" => full.fetch("findings").size, "omitted" => full.fetch("findings").size - 5)
    expect(summary.fetch("finding_summary")).to eq(full.fetch("finding_summary"))
    expect(summary.fetch("worktree")).to eq(full.fetch("worktree"))
    expect(summary.dig("findings", "examples").size).to eq(5)
    expect(review(base, "--summary").last).to eq(output)
    expect(review(base).last).to eq(full_output)
  end

  it "compares dynamic references with the touched file baseline" do
    path = "lib/dynamic.rb"
    write(path, "class Dynamic; def self.load; Object.const_get('Dynamic'); end; end\n")
    write("spec/dynamic_spec.rb")
    base = commit
    write(path, File.read(File.join(@root, path)) + "# unchanged reference\n")

    report, error, status = review(base)

    expect(status.exitstatus).to eq(2), error
    finding = report.fetch("findings").find { |item| item.fetch("code") == "dynamic_reference" }
    expect(finding.fetch("evidence")).to include("previous_occurrences" => 1, "current_occurrences" => 1,
      "change_status" => "unchanged")
    expect(finding.fetch("confidence")).to eq("low")
  end

  it "preserves distinct dynamic references on the same line" do
    path = "lib/dynamic.rb"
    write(path, "class Dynamic; def self.load; Object.const_get('First'); Object.const_get('Second'); end; end\n")
    write("spec/dynamic_spec.rb")
    base = commit
    write(path, File.read(File.join(@root, path)) + "# changed\n")

    report, error, status = review(base)

    expect(status.exitstatus).to eq(2), error
    findings = report.fetch("findings").select { |item| item.fetch("code") == "dynamic_reference" }
    expect(findings.size).to eq(2)
    expect(findings.map { |item| item.dig("location", "line") }.uniq).to eq([1])
    expect(findings.map { |item| item.fetch("evidence") }.uniq.size).to eq(1)
  end

  it "recognizes duplicate bodies already present in a touched file" do
    path = "lib/duplicate.rb"
    write(path, <<~SOURCE)
      class Duplicate
        def first
          one
          two
          three
        end

        def second
          one
          two
          three
        end
      end
    SOURCE
    write("spec/duplicate_spec.rb")
    base = commit
    write(path, File.read(File.join(@root, path)) + "# unchanged bodies\n")

    report, error, status = review(base)

    expect(status.exitstatus).to eq(2), error
    finding = report.fetch("findings").find { |item| item.fetch("code") == "duplicate_method_body" }
    expect(finding.fetch("evidence")).to include("previous_occurrences" => 2, "current_occurrences" => 2,
      "change_status" => "existing")
  end

  it "marks incomplete discovery for human review and reports tool failures separately" do
    base = git("rev-parse", "HEAD")
    write("app/models/broken.rb", "class Broken\n")
    report, error, status = review(base)
    expect(status.exitstatus).to eq(2), error
    expect(report).to include("complete" => false, "result" => "review_required")
    expect(report.fetch("findings").map { |finding| finding.fetch("code") }).to include("analysis_incomplete")

    missing_base = cli("review", "--base", "missing-ref", "--json")
    failure = JSON.parse(missing_base.first)
    expect(missing_base.last.exitstatus).to eq(4)
    expect(failure).to include("complete" => false, "result" => "analysis_failure")
    expect(failure.dig("findings", 0, "code")).to eq("analysis_failure")
  end

  it "reports considered project roots and a clean no-change review" do
    write("components/orders/package.yml", "enforce_dependencies: true\n")
    write("components/orders/app/services/total.rb", "class Total; end\n")
    write("components/orders/spec/services/total_spec.rb", "RSpec.describe Total do; end\n")
    base = commit

    report, error, status = review(base)

    expect(status.exitstatus).to eq(0), error
    expect(report).to include("complete" => true, "result" => "clean", "changed_count" => 0)
    expect(report.fetch("layout")).to include("project_roots" => [".", "components/orders"],
      "code_roots" => ["components/orders/app"], "spec_roots" => ["components/orders/spec"])
  end

  it "keeps an omitted hidden package visible when only a root model changes" do
    write("components/.hidden/app/models/secret.rb", "class Secret; end\n")
    write("components/.hidden/spec/models/secret_spec.rb", "RSpec.describe Secret do; end\n")
    write("app/models/price.rb", "class Price; end\n")
    base = commit
    write("app/models/price.rb", "class Price; def self.value; 1; end; end\n")

    report, error, status = review(base)

    expect(status.exitstatus).to eq(2), error
    expect(report).to include("complete" => false, "result" => "review_required")
    expect(report.dig("layout", "omissions").join).to include("components/.hidden")
    expect(report.fetch("recommendation").fetch("action")).to eq("manual_review")
  end

  it "marks a review stale when relevant source changes during analysis" do
    source = write("lib/item.rb", "class Item; end\n")
    base = commit
    write("lib/item.rb", "class Item; def run; true; end; end\n")
    captures = 0
    allow_any_instance_of(ActiveImpact::Verification::WorktreeFingerprint).to receive(:capture).and_wrap_original do |original|
      captures += 1
      File.write(source, "class Item; def run; false; end; end\n") if captures == 2
      original.call
    end
    output = StringIO.new
    allow($stdout).to receive(:puts) { |value| output.puts(value) }
    result = nil
    Dir.chdir(@root) { result = ActiveImpact::CLI.new.run(["review", "--base", base, "--json"]) }

    report = JSON.parse(output.string)
    expect(result).to eq(2)
    expect(report).to include("complete" => false, "result" => "review_required")
    expect(report.dig("worktree", "status")).to eq("stale")
    expect(report.fetch("findings").map { |finding| finding.fetch("code") }).to include("analysis_incomplete")
  end

  it "keeps invalid policy input out of the failure report" do
    base = git("rev-parse", "HEAD")
    write(".activeimpact.yml", "secret phrase: never echo this text\n")
    write("lib/changed.rb", "class Changed; end\n")

    report, error, status = review(base)

    expect(status.exitstatus).to eq(4), error
    expect(report.fetch("result")).to eq("analysis_failure")
    expect(report.dig("comparison", "available")).to be(false)
    expect(report.to_s).not_to include("never echo this text")

    summary, error, status = review(base, "--summary")
    expect(status.exitstatus).to eq(4), error
    expect(summary.fetch("findings")).to include("total" => 1, "omitted" => 0)
    expect(summary.fetch("finding_summary")).to eq(report.fetch("finding_summary"))
  end

  it "parses each current and baseline Ruby source once through one shared index" do
    path = "app/models/item.rb"
    write(".activeimpact.yml", policy_source(2))
    previous_source = method_source(2)
    write(path, previous_source)
    write("spec/models/item_spec.rb")
    base = commit
    current_source = method_source(3)
    write(path, current_source)
    output = StringIO.new
    allow($stdout).to receive(:puts) { |value| output.puts(value) }
    expect(ActiveImpact::Audit::Index).to receive(:new).once.and_call_original
    current_source_count = 0
    previous_source_count = 0
    allow(Prism).to receive(:parse).and_wrap_original do |original, source, **options|
      current_source_count += 1 if options[:filepath] == path && source == current_source
      previous_source_count += 1 if options[:filepath] == path && source == previous_source
      original.call(source, **options)
    end

    result = nil
    Dir.chdir(@root) do
      result = ActiveImpact::CLI.new.run(["review", "--base", base, "--json"])
    end

    expect(result).to eq(3)
    expect(JSON.parse(output.string).fetch("result")).to eq("policy_failure")
    expect(current_source_count).to eq(1)
    expect(previous_source_count).to eq(1)
  end

  it "keeps baseline parse errors fail-closed when sharing parsed definitions" do
    path = write("lib/broken.rb", "class Broken\n")
    base = commit
    File.write(path, "class Broken; end\n")

    report, error, status = review(base)

    expect(status.exitstatus).to eq(4), error
    expect(report.fetch("result")).to eq("analysis_failure")
  end
end
