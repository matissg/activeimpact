# frozen_string_literal: true

require "activeimpact"
require "activeimpact/audit"
require "json"

abort "Usage: ruby -Ilib benchmark/audit.rb ROOT [ROOT ...]" if ARGV.empty?

ARGV.each do |root|
  GC.start
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  report = ActiveImpact::Audit.new(root).report
  seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  files = report.fetch(:files)
  edges = report.fetch(:edges)
  puts JSON.generate(
    version: ActiveImpact::VERSION, project: File.basename(File.expand_path(root)), seconds: seconds.round(3),
    files: files.size, warnings: report.fetch(:warnings).size, references: edges.size,
    incomplete_erb: files.count { |file| file[:incomplete] && file[:path].end_with?(".erb") },
    routed_controllers: edges.filter_map { |edge| edge[:target] if edge[:kind] == :route }.uniq.size,
    classifications: files.map { |file| file[:classification] }.tally
  )
end
