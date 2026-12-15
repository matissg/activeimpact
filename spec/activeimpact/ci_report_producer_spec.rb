# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../support/repository"

RSpec.describe "GitHub Actions CI report producer" do
  let(:root) { Dir.mktmpdir("activeimpact-report-producer-") }
  include_context "a Git project"

  after { FileUtils.remove_entry(root) }

  it "converts real RSpec JSON and SimpleCov resultset files into a bounded local manifest" do
    coverage = File.join(root, "coverage")
    FileUtils.mkdir_p(coverage)
    proof_path = File.join(root, "provenance.json")
    rspec_path = File.join(root, "rspec.json")
    output = File.join(root, "artifacts")
    write_provenance(proof_path)
    write_rspec_results(rspec_path)
    File.write(File.join(coverage, ".resultset.json"), JSON.generate("Sensitive canary" => {"coverage" => {
      "/runner/private/#{"nested/" * 24}quote.rb" => {"lines" => [nil, 1, 0], "branches" => {"private branch" => {}}}
    }, "timestamp" => 1_765_000_000}))

    stdout, stderr, status = produce(proof_path, rspec_path, output)
    expect(status).to be_success, stderr
    report_path = File.join(output, "activeimpact-ci-report.json")
    raw, error, status = cli("evidence", "--base", "HEAD", "--ci-report", report_path, "--json")
    expect(status.exitstatus).to eq(2), error
    result = JSON.parse(raw).dig("evidence", "ci_report")
    expect(result).to include("status" => "matched", "complete" => true, "passed" => false, "authenticated" => false)
    expect(result.fetch("tests")).to include("examples" => 2, "failures" => 1)
    expect(result.fetch("line_coverage")).to include("covered" => 1, "executable" => 2, "attribution" => "unmapped",
      "branch_coverage" => "unavailable")
    [stdout, File.read(report_path), File.read(File.join(output, "junit.xml")),
      File.read(File.join(output, "simplecov-resultset.json"))].each do |text|
      expect(text).not_to match(%r{/runner/private|Sensitive canary|branches|private branch})
    end
  end

  it "allows missing coverage and rejects a malformed supplied resultset without exposing its contents" do
    proof = File.join(root, "proof.json")
    results = File.join(root, "results.json")
    output = File.join(root, "report")
    write_provenance(proof)
    write_rspec_results(results)
    expect(produce(proof, results, output).last).to be_success
    expect(JSON.parse(File.read(File.join(output, "activeimpact-ci-report.json"))).fetch("coverage")).to be_nil
    FileUtils.mkdir_p(File.join(root, "coverage"))
    File.write(File.join(root, "coverage/.resultset.json"), "Sensitive canary")
    _, error, status = produce(proof, results, File.join(root, "invalid"))
    expect(status).not_to be_success
    expect(error).to include("Invalid SimpleCov resultset")
    expect(error).not_to include("Sensitive canary")
  end

  private

  def write_provenance(path)
    git("remote", "add", "origin", "https://github.com/example/sample.git")
    write("spec/canary_spec.rb")
    commit
    proof, error, status = cli("evidence", "--base", "HEAD", "--json")
    expect(status.exitstatus).to eq(2), error
    File.write(path, proof)
  end

  def write_rspec_results(path)
    spec = File.join(root, "spec/canary_spec.rb")
    FileUtils.mkdir_p(File.dirname(spec))
    File.write(spec, <<~SPEC)
      RSpec.describe "Sensitive canary" do
        it("passes") { expect(1).to eq(1) }
        it("fails") { expect(1).to eq(2) }
      end
    SPEC
    _stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-S", "rspec", "--format", "json", "--out", path,
      spec, chdir: root)
    expect(status.exitstatus).to eq(1), stderr
  end

  def produce(provenance, rspec, output)
    script = File.expand_path("../../examples/github-actions/build-activeimpact-ci-report.rb", __dir__)
    environment = {"ACTIVEIMPACT_TEST_CONCLUSION" => "failure", "ACTIVEIMPACT_PROVIDER_CONCLUSION" => "failure",
                   "ACTIVEIMPACT_SIMPLECOV_VERSION" => "0.22.0", "GITHUB_RUN_ID" => "synthetic-run", "GITHUB_RUN_ATTEMPT" => "1"}
    Open3.capture3(environment, RbConfig.ruby, "-Ilib", script, provenance, rspec,
      "coverage/.resultset.json", output, chdir: root)
  end
end
