# frozen_string_literal: true

require "json"
require "tmpdir"
require "activeimpact/verification/ci_report"

RSpec.describe ActiveImpact::Verification::CiReport do
  let(:root) { Dir.mktmpdir("activeimpact-ci-report-") }
  let(:request) do
    {base: "a" * 40, head: "b" * 40, tested_commit: "b" * 40,
     inputs_digest: "c" * 64, content_digest: "d" * 64, analyzer_version: "0.1.0.alpha.6",
     eligible_spec_count: 2, repository_digest: "f" * 64, policy_digest: "9" * 64}
  end

  after { FileUtils.remove_entry(root) }

  def report(overrides = {}, duplicate_xml: false, zero_tests: false, symlink_xml: false, with_retry: false, **fields)
    overrides = overrides.merge(fields)
    manifest = {
      "schema_version" => 1,
      "provenance" => {"base" => request[:base], "head" => request[:head], "tested_commit" => request[:tested_commit],
                       "run_kind" => "head", "run_id" => "run-1", "attempt" => 1, "suite" => "full",
                       "inputs_digest" => request[:inputs_digest], "content_digest" => request[:content_digest],
                       "analyzer_version" => request[:analyzer_version], "repository_digest" => request[:repository_digest], "policy_digest" => request[:policy_digest], "eligible_spec_count" => request[:eligible_spec_count]},
      "provider" => {"status" => "completed", "conclusion" => "success"},
      "expected" => {"checks" => ["ruby-3.4", "ruby-4.0"], "shards" => ["unit-1", "unit-2"]},
      "checks" => [{"id" => "ruby-3.4", "kind" => "tests", "conclusion" => "success"},
        {"id" => "ruby-4.0", "kind" => "tests", "conclusion" => "success"}],
      "executions" => [execution("unit-1", "one.xml", retries: with_retry ? 1 : 0), execution("unit-2", "two.xml")],
      "coverage" => {"format" => "simplecov-resultset", "path" => "coverage.json", "producer_version" => "0.22.0"}
    }.merge(overrides)
    File.write(File.join(root, "report.json"), JSON.generate(manifest))
    File.write(File.join(root, "one.xml"), zero_tests ? junit("one", zero: true) : junit("one", with_retry: with_retry))
    File.write(File.join(root, "two.xml"), duplicate_xml ? junit("one") : junit("two"))
    if symlink_xml
      File.unlink(File.join(root, "one.xml"))
      File.symlink("/etc/passwd", File.join(root, "one.xml"))
    end
    File.write(File.join(root, "coverage.json"), JSON.generate("RSpec" => {"coverage" => {
      "/runner/app/a.rb" => [nil, 1, 0], "/runner/app/b.rb" => [1, nil]
    }}))
    described_class.new(path: File.join(root, "report.json"), request: request).to_h
  end

  it "merges SimpleCov 0.22 file objects across shards and leaves branches unassessed" do
    path = "/runner/#{"long/" * 40}quote.rb"
    source = JSON.generate(
      "first" => {"coverage" => {path => {"lines" => [nil, 1, 0], "branches" => {}}}, "timestamp" => 1_765_000_000},
      "second" => {"coverage" => {path => {"lines" => [nil, 0, 0]}}}
    )
    expect(ActiveImpact::Verification::CiReportCoverage.read(source)).to include(files: 1, executable: 2,
      covered: 1, branch_coverage: "unavailable", attribution: "unmapped")
  end

  it "distinguishes absent coverage from malformed file objects" do
    expect(report("coverage" => nil).dig(:line_coverage, :status)).to eq("missing")
    expect(report.dig(:line_coverage, :status)).to eq("reported")
    File.write(File.join(root, "coverage.json"), '{"RSpec":{"coverage":{"lib/quote.rb":{"lines":[-1]}}}}')
    manifest = File.join(root, "report.json")
    expect(described_class.new(path: manifest, request: request).to_h.fetch(:status)).to eq("invalid")
    [{"branches" => {}}, {"lines" => [nil, -1]}, {"lines" => "0"}, {"lines" => [1], "branches" => 1}].each do |data|
      source = JSON.generate("RSpec" => {"coverage" => {"lib/quote.rb" => data}})
      expect { ActiveImpact::Verification::CiReportCoverage.read(source) }.to raise_error(ArgumentError)
    end
    source = JSON.generate("RSpec" => {"coverage" => {"x" * 4097 => {"lines" => [1]}}})
    expect { ActiveImpact::Verification::CiReportCoverage.read(source) }.to raise_error(ArgumentError)
  end

  def execution(shard, xml, retries: 0)
    {"shard" => shard, "check" => (shard == "unit-1") ? "ruby-3.4" : "ruby-4.0",
     "suite" => "full", "attempt" => 1, "conclusion" => "success",
     "counts" => {"examples" => 1, "failures" => 0, "errors" => 0, "unattributed_errors" => 0,
                  "skipped" => 0, "retries" => retries,
                  "retry_failures" => retries, "retry_errors" => 0}, "junit" => xml}
  end

  def junit(name, zero: false, with_retry: false)
    count = zero ? 0 : 1
    attempts = with_retry ? "attempt=\"2\"" : ""
    retry_result = with_retry ? "<rerunFailure/>" : ""
    cases = zero ? "" : "<testcase classname=\"X\" name=\"#{name}\" #{attempts}>#{retry_result}</testcase>"
    "<testsuites name=\"full\"><testsuite name=\"#{name}\" tests=\"#{count}\" failures=\"0\">#{cases}</testsuite></testsuites>"
  end

  it "reconciles independent expected checks and shards with JUnit and SimpleCov without authenticating them" do
    result = report

    expect(result).to include(status: "matched", reported: true, matched: true, authenticated: false, complete: true)
    expect(result.fetch(:tests)).to include(examples: 2, failures: 0, errors: 0, skipped: 0)
    expect(result.fetch(:line_coverage)).to include(covered: 2, executable: 3, gate: "not_assessed")
    expect(JSON.generate(result)).not_to include("/runner", "X", "one.xml")
  end

  it "marks another tested commit stale even when the provider and all checks are green" do
    result = report("provenance" => {"base" => request[:base], "head" => request[:head], "tested_commit" => "e" * 40,
                                     "run_kind" => "head", "run_id" => "run-1", "attempt" => 1, "suite" => "full",
                                     "inputs_digest" => request[:inputs_digest], "content_digest" => request[:content_digest],
                                     "analyzer_version" => request[:analyzer_version], "repository_digest" => request[:repository_digest], "policy_digest" => request[:policy_digest], "eligible_spec_count" => request[:eligible_spec_count]})
    expect(result).to include(status: "stale", authenticated: false)
  end

  it "reports a missing expected shard as incomplete rather than zero examples" do
    result = report("executions" => [execution("unit-1", "one.xml")])
    expect(result).to include(status: "incomplete", complete: false)
    expect(result.fetch(:missing_shards)).to eq(1)
  end

  it "marks a provider failure and failed check as conflicting report facts" do
    result = report("provider" => {"status" => "completed", "conclusion" => "success"},
      "checks" => [{"id" => "ruby-3.4", "kind" => "tests", "conclusion" => "failure"},
        {"id" => "ruby-4.0", "kind" => "tests", "conclusion" => "success"}])
    expect(result).to include(status: "conflicting", complete: true)
  end

  it "keeps a failed coverage gate visible when all reported tests pass" do
    result = report("expected" => {"checks" => ["ruby-3.4", "ruby-4.0", "coverage"], "shards" => ["unit-1", "unit-2"]},
      "checks" => [{"id" => "ruby-3.4", "kind" => "tests", "conclusion" => "success"},
        {"id" => "ruby-4.0", "kind" => "tests", "conclusion" => "success"},
        {"id" => "coverage", "kind" => "coverage", "conclusion" => "failure"}])
    expect(result.fetch(:status)).to eq("conflicting")
    expect(result.fetch(:passed)).to be(false)
    expect(result.dig(:checks, :failed_coverage_gates)).to eq(1)
    expect(result.dig(:tests, :failures)).to eq(0)
  end

  it "keeps merge candidates reported but incomplete and rejects a different declared JUnit suite" do
    merge = report("provenance" => {"base" => request[:base], "head" => request[:head], "tested_commit" => "e" * 40,
                                    "run_kind" => "merge", "run_id" => "run-1", "attempt" => 1, "suite" => "full",
                                    "inputs_digest" => request[:inputs_digest], "content_digest" => request[:content_digest],
                                    "analyzer_version" => request[:analyzer_version], "repository_digest" => request[:repository_digest],
                                    "policy_digest" => request[:policy_digest], "eligible_spec_count" => request[:eligible_spec_count]})
    expect(merge).to include(status: "incomplete", run_type: "merge", passed: false)
    expect { ActiveImpact::Verification::CiReportJunit.read(junit("one"), expected_suite: "another") }
      .to raise_error(ArgumentError)
  end

  it "keeps a zero-example shard incomplete" do
    executions = [execution("unit-1", "one.xml").merge("counts" => {"examples" => 0, "failures" => 0,
                                                                    "errors" => 0, "unattributed_errors" => 0, "skipped" => 0, "retries" => 0,
                                                                    "retry_failures" => 0, "retry_errors" => 0}), execution("unit-2", "two.xml")]
    result = report("executions" => executions, "checks" => [{"id" => "ruby-3.4", "kind" => "tests", "conclusion" => "success"},
      {"id" => "ruby-4.0", "kind" => "tests", "conclusion" => "success"}], :duplicate_xml => false, :zero_tests => true)
    expect(result).to include(status: "incomplete", passed: false)
  end

  it "flags repeated artifact contents without deduplicating away the conflict" do
    result = report(duplicate_xml: true)
    expect(result.fetch(:status)).to eq("conflicting")
    expect(result.dig(:tests, :duplicates)).to eq(1)
    expect(result.dig(:tests, :examples)).to eq(1)
  end

  it "preserves reported retry counts and refuses to call a retried suite a clean pass" do
    result = report(with_retry: true)
    expect(result.fetch(:status)).to eq("conflicting")
    expect(result).to include(passed: false)
    expect(result.dig(:tests, :retries)).to eq(1)
    expect(result.dig(:tests, :retry_failures)).to eq(1)
  end

  it "rejects a mixed attempt and a symlinked XML artifact" do
    mixed = report("executions" => [execution("unit-1", "one.xml").merge("attempt" => 2), execution("unit-2", "two.xml")])
    expect(mixed.fetch(:status)).to eq("invalid")
    linked = report({}, symlink_xml: true)
    expect(linked.fetch(:status)).to eq("invalid")
  end

  it "rejects DTD XML, unknown schema versions and oversized manifests" do
    expect { ActiveImpact::Verification::CiReportJunit.read("<!DOCTYPE x><testsuites/>", expected_suite: "full") }
      .to raise_error(ArgumentError)
    expect(report("schema_version" => 2).fetch(:status)).to eq("invalid")
    path = File.join(root, "large.json")
    File.write(path, "x" * (ActiveImpact::Verification::CiReportFile::MAX_BYTES + 1))
    expect(described_class.new(path: path, request: request).to_h.fetch(:status)).to eq("invalid")
  end

  it "reconciles testsuites aggregate counters with its child suites" do
    valid = "<testsuites name=\"full\" tests=\"2\" failures=\"0\"><testsuite name=\"one\" tests=\"1\"><testcase classname=\"X\" name=\"one\"/></testsuite><testsuite name=\"two\" tests=\"1\"><testcase classname=\"X\" name=\"two\"/></testsuite></testsuites>"
    mismatch = valid.sub('tests="2"', 'tests="3"')

    expect(ActiveImpact::Verification::CiReportJunit.read(valid, expected_suite: "full")[:examples]).to eq(2)
    expect { ActiveImpact::Verification::CiReportJunit.read(mismatch, expected_suite: "full") }.to raise_error(ArgumentError)
  end

  it "rejects duplicate JSON keys, unsafe artifact paths and DTD input with bounded errors" do
    File.write(File.join(root, "report.json"), '{"schema_version":1,"schema_version":1}')
    expect(described_class.new(path: File.join(root, "report.json"), request: request).to_h.fetch(:status)).to eq("invalid")
    expect { described_class.new(path: File.join(root, "../report.json"), request: request).to_h }.not_to raise_error
  end
end
