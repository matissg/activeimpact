# frozen_string_literal: true

require "fileutils"
require "digest"
require "json"
require "activeimpact/verification/ci_report"

module ActiveImpactCiReportProducer
  def self.run(provenance_path:, rspec_json_path:, coverage_path:, output_dir:)
    proof = JSON.parse(safe_read(provenance_path) || raise(ArgumentError)).fetch("provenance")
    report_dir = File.expand_path(output_dir)
    FileUtils.mkdir_p(report_dir)
    test_result = junit_summary(rspec_json_path, report_dir)
    coverage = coverage_summary(coverage_path, report_dir)
    check = token(ENV.fetch("ACTIVEIMPACT_CHECK_ID", "full-rspec"))
    shard = token(ENV.fetch("ACTIVEIMPACT_SHARD_ID", "full"))
    attempt = Integer(ENV.fetch("GITHUB_RUN_ATTEMPT"), 10)
    conclusion = conclusion(ENV.fetch("ACTIVEIMPACT_TEST_CONCLUSION"))
    report = {"schema_version" => 1, "provenance" => provenance(proof, attempt),
              "provider" => {"status" => "completed", "conclusion" => conclusion(ENV.fetch("ACTIVEIMPACT_PROVIDER_CONCLUSION"))},
              "expected" => {"checks" => [check], "shards" => [shard]},
              "checks" => [{"id" => check, "kind" => "tests", "conclusion" => conclusion}],
              "executions" => test_result ? [execution(test_result, check, shard, attempt)] : [], "coverage" => coverage}
    File.write(File.join(report_dir, "activeimpact-ci-report.json"), JSON.pretty_generate(report))
  end

  def self.junit_summary(path, output_dir)
    data = JSON.parse(safe_read(path) || raise(ArgumentError))
    examples, summary = data.values_at("examples", "summary")
    return unless valid_examples?(examples, summary)
    source = junit_xml(examples, summary)
    output = File.join(output_dir, "junit.xml")
    File.write(output, source)
    ActiveImpact::Verification::CiReportJunit.read(source, expected_suite: "full")
  rescue Errno::ENOENT, ArgumentError, JSON::ParserError, KeyError, TypeError
    nil
  end

  def self.valid_examples?(examples, summary)
    examples.is_a?(Array) && summary.is_a?(Hash) && examples.size <= 100_000 &&
      examples.all? { |example|
        example.is_a?(Hash) && %w[passed pending failed].include?(example["status"]) &&
          example["file_path"].is_a?(String) && example["full_description"].is_a?(String)
      } &&
      summary["example_count"] == examples.size && summary["failure_count"] == examples.count { |example| example["status"] == "failed" } &&
      summary.fetch("errors_outside_of_examples_count", 0).is_a?(Integer) && summary.fetch("errors_outside_of_examples_count", 0).between?(0, 100_000)
  end

  def self.junit_xml(examples, summary)
    failures = examples.count { |example| example["status"] == "failed" }
    skipped = examples.count { |example| example["status"] == "pending" }
    errors = summary.fetch("errors_outside_of_examples_count", 0)
    cases = examples.each_with_index.map { |example, index| junit_case(example, index) }.join
    "<testsuites name=\"full\"><testsuite name=\"full\" tests=\"#{examples.size}\" failures=\"#{failures}\" " \
      "errors=\"#{errors}\" skipped=\"#{skipped}\">#{cases}</testsuite></testsuites>"
  end

  def self.junit_case(example, index)
    path = Digest::SHA256.hexdigest(example.fetch("file_path").to_s)[0, 16]
    name = Digest::SHA256.hexdigest([example.fetch("full_description"), index].join("\0"))[0, 16]
    child = {"passed" => "", "pending" => "<skipped/>", "failed" => "<failure/>"}.fetch(example.fetch("status"))
    "<testcase classname=\"#{path}\" name=\"#{name}\">#{child}</testcase>"
  end

  def self.coverage_summary(path, output_dir)
    return unless safe_coverage_path?(path) && ENV["ACTIVEIMPACT_SIMPLECOV_VERSION"] == "0.22.0"
    source = safe_read(path)
    return unless source
    ActiveImpact::Verification::CiReportCoverage.read(source)
    output = File.join(output_dir, "simplecov-resultset.json")
    File.write(output, JSON.generate(sanitized_coverage(source)))
    {"format" => "simplecov-resultset", "path" => "simplecov-resultset.json", "producer_version" => "0.22.0"}
  rescue ArgumentError, JSON::ParserError
    nil
  end

  def self.safe_read(path)
    raise ArgumentError unless File.const_defined?(:NOFOLLOW)
    file = File.open(path, File::RDONLY | File::NOFOLLOW)
    before = file.stat
    source = file.read(ActiveImpact::Verification::CiReportFile::MAX_BYTES + 1)
    return unless safe_source?(file, before, source)
    source.force_encoding(Encoding::UTF_8)
    source if source.valid_encoding?
  ensure
    file&.close
  end

  def self.safe_source?(file, before, source)
    before.file? && before.size <= ActiveImpact::Verification::CiReportFile::MAX_BYTES &&
      source.bytesize == before.size && [before.dev, before.ino, before.mtime, before.ctime] ==
        [file.stat.dev, file.stat.ino, file.stat.mtime, file.stat.ctime]
  end

  def self.safe_coverage_path?(path)
    return false unless path.is_a?(String) && !path.start_with?("/")
    parts = path.split("/", -1)
    return false if parts.empty? || parts.any? { |part| part.empty? || %w[. ..].include?(part) }
    current = Dir.pwd
    parts.each { |part|
      current = File.join(current, part)
      return false if File.lstat(current).symlink?
    }
    File.file?(current)
  rescue SystemCallError
    false
  end

  def self.sanitized_coverage(source)
    resultsets = ActiveImpact::Verification::CiReportFile.parse_json(source)
    resultsets.to_h do |name, result|
      coverage = result.fetch("coverage").to_h do |path, lines|
        [Digest::SHA256.hexdigest(path), lines]
      end
      [name, {"coverage" => coverage}]
    end
  end

  def self.provenance(proof, attempt)
    proof.merge("tested_commit" => proof.fetch("head"), "run_kind" => "head",
      "run_id" => token(ENV.fetch("GITHUB_RUN_ID")), "attempt" => attempt, "suite" => "full")
  end

  def self.execution(result, check, shard, attempt)
    counts = result.slice(:examples, :failures, :errors, :unattributed_errors, :skipped, :retries, :retry_failures, :retry_errors)
      .transform_keys(&:to_s)
    {"shard" => shard, "check" => check, "suite" => "full", "attempt" => attempt,
     "conclusion" => conclusion(ENV.fetch("ACTIVEIMPACT_TEST_CONCLUSION")), "counts" => counts, "junit" => "junit.xml"}
  end

  def self.conclusion(value)
    {"success" => "success", "failure" => "failure"}.fetch(value)
  end

  def self.token(value)
    raise ArgumentError unless value.match?(/\A[a-zA-Z0-9._-]{1,120}\z/)
    value
  end
end

if $PROGRAM_NAME == __FILE__
  ActiveImpactCiReportProducer.run(provenance_path: ARGV.fetch(0), rspec_json_path: ARGV.fetch(1),
    coverage_path: ARGV.fetch(2), output_dir: ARGV.fetch(3))
end
