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
    @target_digests = JSON.parse(ENV.fetch("ACTIVEIMPACT_RSPEC_TARGET_DIGESTS"))
    @counts = @target_digests.to_h { |digest| [digest, empty_counts] }
    @closed = false
  end

  def start(_notification)
    @dry_run = RSpec.configuration.dry_run?
    @files_to_run = RSpec.configuration.files_to_run.filter_map { |path| target_digest(path) }.uniq.sort_by(&:b)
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

  def increment(name, example)
    digest = example_digest(example)
    @counts[digest][name] += 1 if digest && @counts.key?(digest)
  end

  def example_digest(example)
    group_path = example.metadata.dig(:example_group, :file_path)
    [group_path, example.metadata[:file_path]].compact.filter_map { |path| target_digest(path) }
      .find { |digest| @counts.key?(digest) }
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
               files_to_run: @files_to_run, targets: target_counts}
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
