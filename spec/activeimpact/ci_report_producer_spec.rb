# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "activeimpact/verification/ci_report"

RSpec.describe "GitHub Actions CI report producer" do
  let(:root) { Dir.mktmpdir("activeimpact-report-producer-") }
  let(:request) do
    {base: "a" * 40, head: "b" * 40, tested_commit: "b" * 40, inputs_digest: "c" * 64,
     content_digest: "d" * 64, analyzer_version: "0.1.0.alpha.6", repository_digest: "f" * 64,
     policy_digest: "9" * 64, eligible_spec_count: 1}
  end

  after { FileUtils.remove_entry(root) }

  it "converts real RSpec JSON and SimpleCov resultset files into a bounded local manifest" do
    coverage = File.join(root, "coverage")
    FileUtils.mkdir_p(coverage)
    proof_path = File.join(root, "provenance.json")
    rspec_path = File.join(root, "rspec.json")
    output = File.join(root, "artifacts")
    write_provenance(proof_path)
    write_rspec_results(rspec_path)
    File.write(File.join(coverage, ".resultset.json"), JSON.generate("RSpec" => {"coverage" => {
      "/runner/private/spec.rb" => [nil, 1, 0]
    }}))

    stdout, stderr, status = produce(proof_path, rspec_path, output)
    expect(status).to be_success, stderr
    report_path = File.join(output, "activeimpact-ci-report.json")
    result = ActiveImpact::Verification::CiReport.new(path: report_path, request: request).to_h

    expect(result).to include(status: "matched", complete: true, passed: false)
    expect(result.dig(:tests, :examples)).to eq(2)
    expect(result.dig(:tests, :failures)).to eq(1)
    expect(result.dig(:line_coverage)).to include(covered: 1, executable: 2, attribution: "unmapped")
    [stdout, File.read(report_path), File.read(File.join(output, "junit.xml")),
      File.read(File.join(output, "simplecov-resultset.json"))].each do |text|
      expect(text).not_to include("/runner/private", "Sensitive canary")
    end
  end

  private

  def write_provenance(path)
    File.write(path, JSON.generate("provenance" => request.transform_keys(&:to_s)))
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
