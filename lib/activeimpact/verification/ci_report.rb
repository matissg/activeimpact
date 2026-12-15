# frozen_string_literal: true

require "digest"
require_relative "ci_report_file"
require_relative "ci_report_manifest"
require_relative "ci_report_junit"
require_relative "ci_report_coverage"

module ActiveImpact
  class Verification::CiReport
    def initialize(path:, request:)
      @path = path
      @request = request
    end

    def to_h
      @file = Verification::CiReportFile.new(@path)
      manifest = @file.manifest
      return invalid unless Verification::CiReportManifest.valid?(manifest)
      assess(manifest)
    rescue ArgumentError, IOError, SystemCallError, JSON::ParserError, REXML::ParseException, KeyError
      invalid
    end

    private

    def assess(manifest)
      executions = manifest.fetch("executions").map { |row| execution(row) }
      checks = manifest.fetch("checks")
      coverage = coverage_result(manifest["coverage"])
      status = report_status(manifest, checks, executions)
      {status: status, reported: true, matched: status == "matched", authenticated: false,
       complete: complete?(manifest, checks, executions),
       passed: passed?(manifest, checks, executions),
       run_type: manifest.dig("provenance", "run_kind"), attempt: manifest.dig("provenance", "attempt"),
       run_id_digest: Digest::SHA256.hexdigest(manifest.dig("provenance", "run_id")),
       provider: manifest.fetch("provider"), checks: check_counts(manifest, checks),
       expected_shards: manifest.dig("expected", "shards").size,
       observed_shards: executions.size, missing_shards: missing_shards(manifest, executions),
       tests: test_totals(executions), line_coverage: coverage}
    end

    def execution(row)
      counts = row.fetch("counts")
      source = @file.artifact(row.fetch("junit"))
      actual = Verification::CiReportJunit.read(source, expected_suite: row.fetch("suite"))
      duplicate = duplicate_artifact?(source)
      raise ArgumentError unless %w[examples failures errors skipped unattributed_errors retries retry_failures retry_errors].all? do |key|
        value = counts.fetch(key, (key == "retries") ? 0 : nil)
        value.is_a?(Integer) && value >= 0 && value == actual.fetch(key.to_sym)
      end
      {shard: row.fetch("shard"), check: row.fetch("check"), conclusion: row.fetch("conclusion"),
       examples: duplicate.positive? ? 0 : actual[:examples], failures: actual[:failures], errors: actual[:errors],
       skipped: actual[:skipped], unattributed_errors: actual[:unattributed_errors], retries: actual[:retries],
       retry_failures: actual[:retry_failures], retry_errors: actual[:retry_errors],
       duplicates: actual[:duplicates] + duplicate}
    end

    def report_status(manifest, checks, executions)
      return "stale" unless matching_provenance?(manifest.fetch("provenance"))
      return "conflicting" if executions.any? { |row| row[:duplicates].positive? || row[:retries].positive? } ||
        green_with_failures?(manifest, checks, executions) || failed_provider_with_green_checks?(manifest, checks, executions)
      return "incomplete" unless complete?(manifest, checks, executions)
      return "incomplete" if manifest.dig("provider", "status") != "completed" ||
        manifest.dig("provenance", "run_kind") == "merge"
      "matched"
    end

    def matching_provenance?(proof)
      %i[base head inputs_digest content_digest analyzer_version repository_digest policy_digest eligible_spec_count].all? do |key|
        proof.fetch(key.to_s) == value(@request, key)
      end && (proof.fetch("run_kind") == "merge" || proof.fetch("tested_commit") == value(@request, :tested_commit))
    end

    def complete?(manifest, checks, executions)
      expected = manifest.fetch("expected")
      check_ids = checks.map { |row| row["id"] }
      shard_ids = executions.map { |row| row[:shard] }
      expected.fetch("checks").sort == check_ids.sort && expected.fetch("shards").sort == shard_ids.sort &&
        executions.all? { |row| row[:examples].positive? && row[:conclusion] != "cancelled" && row[:skipped].zero? } &&
        checks.all? { |row| row["conclusion"] != "cancelled" }
    end

    def passed?(manifest, checks, executions)
      complete?(manifest, checks, executions) && manifest.dig("provider", "status") == "completed" &&
        manifest.dig("provenance", "run_kind") == "head" &&
        manifest.dig("provider", "conclusion") == "success" &&
        checks.all? { |row| row["conclusion"] == "success" } && executions.all? do |row|
          row[:conclusion] == "success" && row[:failures].zero? && row[:errors].zero? && row[:retries].zero?
        end
    end

    def green_with_failures?(manifest, checks, executions)
      manifest.dig("provider", "status") == "completed" && manifest.dig("provider", "conclusion") == "success" &&
        (checks.any? { |row| row["conclusion"] != "success" } ||
          executions.any? { |row| row[:conclusion] != "success" || row[:failures].positive? || row[:errors].positive? })
    end

    def failed_provider_with_green_checks?(manifest, checks, executions)
      manifest.dig("provider", "status") == "completed" && manifest.dig("provider", "conclusion") == "failure" &&
        checks.all? { |row| row["conclusion"] == "success" } &&
        executions.all? { |row| row[:conclusion] == "success" && row[:failures].zero? && row[:errors].zero? }
    end

    def duplicate_artifact?(source)
      digest = Digest::SHA256.hexdigest(source)
      @artifact_digests ||= Set.new
      @artifact_digests.add?(digest) ? 0 : 1
    end

    def check_counts(manifest, checks)
      expected = manifest.dig("expected", "checks")
      {expected: expected.size, observed: checks.size, missing: (expected - checks.map { |row| row["id"] }).size,
       failed: checks.count { |row| row["conclusion"] == "failure" },
       failed_coverage_gates: checks.count { |row| row["kind"] == "coverage" && row["conclusion"] == "failure" },
       cancelled: checks.count { |row| row["conclusion"] == "cancelled" }}
    end

    def missing_shards(manifest, executions)
      (manifest.dig("expected", "shards") - executions.map { |row| row[:shard] }).size
    end

    def test_totals(executions)
      %i[examples failures errors skipped unattributed_errors retries retry_failures retry_errors duplicates].to_h do |field|
        [field, executions.sum { |row| row[field] }]
      end
    end

    def coverage_result(coverage)
      return {status: "missing", gate: "not_assessed"} unless coverage
      value = Verification::CiReportCoverage.read(@file.artifact(coverage.fetch("path")))
      value.merge(status: "reported", producer_version: coverage.fetch("producer_version"))
    end

    def value(object, key)
      object.fetch(key)
    end

    def invalid
      {status: "invalid", reported: false, matched: false, authenticated: false,
       complete: false, reason: "malformed_or_unsafe_report"}
    end
  end
end
