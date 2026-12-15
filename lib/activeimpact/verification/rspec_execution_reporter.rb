# frozen_string_literal: true

require "digest"
require "json"
require "tempfile"
require_relative "rspec_execution_evidence"
require "rspec/core"

class ActiveImpactRSpecExecutionReporter
  MAX_BYTES = ActiveImpact::Verification::RSpecExecutionEvidence.max_bytes

  def initialize
    @root = File.realpath(Dir.pwd)
    @path = ENV.fetch("ACTIVEIMPACT_RSPEC_EVIDENCE_PATH")
    @target_digests = target_manifest
    @counts = @target_digests.to_h { |digest| [digest, empty_counts] }
    @closed = false
  end

  def start(_notification)
    @dry_run = RSpec.configuration.dry_run?
    paths = RSpec.configuration.files_to_run
    limit = ActiveImpact::Verification::RSpecExecutionEvidence.max_targets
    @files_to_run = if paths.size > limit
      ["foreign"]
    else
      paths.map { |path| target_digest(path) || "foreign" }.sort_by(&:b)
    end
    RSpec.world.all_examples.each { |example| increment(:defined, example) }
  end

  def example_started(notification)
    increment(:started, notification.example)
  end

  def example_passed(notification)
    increment(:passed, notification.example)
  end

  def example_failed(notification)
    increment(:failed, notification.example)
  end

  def example_pending(notification)
    increment(:pending, notification.example)
  end

  def close(_notification)
    return if @closed
    write_evidence
  rescue SystemCallError
    nil
  ensure
    @closed = true
  end

  private

  def empty_counts
    {defined: 0, started: 0, passed: 0, failed: 0, pending: 0}
  end

  def target_manifest
    path = ENV.fetch("ACTIVEIMPACT_RSPEC_TARGET_MANIFEST_PATH")
    limit = ActiveImpact::Verification::RSpecExecutionEvidence.max_manifest_bytes
    before = File.lstat(path)
    raise ArgumentError, "RSpec target manifest is invalid" unless before.file? && !before.symlink? &&
      (before.mode & 0o077).zero? && before.size <= limit
    digests = File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
      raise ArgumentError unless same_file?(before, file.stat)
      data = file.read(limit + 1)
      raise ArgumentError unless same_file?(file.stat, File.lstat(path)) && data.bytesize <= limit
      JSON.parse(data, max_nesting: 2)
    end
    evidence = ActiveImpact::Verification::RSpecExecutionEvidence
    raise ArgumentError, "RSpec target manifest is invalid" unless evidence.valid_digest_list?(digests) &&
      digests.size <= evidence.max_targets
    digests
  end

  def same_file?(left, right)
    left.file? && right.file? && left.dev == right.dev && left.ino == right.ino && left.size == right.size
  end

  def increment(name, example)
    digest = example_digest(example)
    @counts[digest][name] += 1 if digest && @counts.key?(digest)
  end

  def example_digest(example)
    paths = [example.metadata.dig(:example_group, :file_path), example.metadata[:file_path]].compact
    digests = paths.filter_map { |path| target_digest(path) }
    digest = digests.find { |value| @counts.key?(value) }
    @unexpected_examples = true if digest.nil? && paths.any?
    digest
  end

  def target_digest(path)
    absolute = File.expand_path(path, @root)
    relative = absolute.delete_prefix("#{@root}/")
    return if relative == absolute || relative.start_with?("../")
    Digest::SHA256.hexdigest(relative.b)
  rescue SystemCallError
    nil
  end

  def write_evidence
    payload = {schema_version: 1, status: "complete", complete: true, dry_run: @dry_run,
               files_to_run: @files_to_run + (@unexpected_examples ? ["foreign"] : []), targets: target_counts}
    contents = JSON.generate(payload)
    return if contents.bytesize > MAX_BYTES
    Tempfile.create([".activeimpact-rspec-", ".json"], File.dirname(@path), mode: 0o600) do |file|
      file.write(contents)
      file.flush
      file.fsync
      File.rename(file.path, @path)
    end
  end

  def target_counts
    @counts.sort_by { |digest, _counts| digest.b }.map do |digest, counts|
      counts.merge(sha256: digest)
    end
  end
end

RSpec.configure do |config|
  listener = ActiveImpactRSpecExecutionReporter.new
  config.reporter.register_listener(listener, :start, :example_started, :example_passed,
    :example_failed, :example_pending, :close)
end
