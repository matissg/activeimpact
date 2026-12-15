# frozen_string_literal: true

require "json"

def valid_rows?(rows)
  return false unless rows.is_a?(Hash) && rows["examples"].is_a?(Array)
  total, omitted = rows.values_at("total", "omitted")
  total.is_a?(Integer) && omitted.is_a?(Integer) && omitted >= 0 &&
    rows["examples"].size == [total, 5].min && total == rows["examples"].size + omitted
end

def text_rows?(rows)
  valid_rows?(rows) && rows["examples"].all? { |value| value.is_a?(String) && !value.empty? }
end

def no_warnings?(scope)
  scope.is_a?(Hash) && scope["other_count"].eql?(0) &&
    scope.values_at("global", "relevant").all? { |rows| valid_rows?(rows) && rows["total"].zero? }
end

begin
  report = JSON.parse($stdin.read)
rescue JSON::ParserError
  abort "ActiveImpact returned malformed JSON"
end

abort "ActiveImpact impact analysis is incomplete" unless report.is_a?(Hash) &&
  report["schema_version"].eql?(1) && report["command"] == "impact" && [true, false].include?(report["complete"])

counts = %w[direct_count additional_count selected_count eligible_spec_count warning_count].map { |key| report[key] }
base = report["base"]
changed_count = report["changed_count"]
unmapped_summary = report["unmapped"]
unsupported_summary = report["unsupported"]
unmapped = unmapped_summary["total"] if unmapped_summary.is_a?(Hash)
unsupported = unsupported_summary["total"] if unsupported_summary.is_a?(Hash)
recommendation = report["recommendation"]
actions = %w[selected_targets full_suite manual_review]
reasons = %w[shared_setup near_full no_targets layout_incomplete unmapped_sources unsupported_executable analysis_incomplete]

abort "ActiveImpact impact summary has invalid counts" unless counts.all? { |count| count.is_a?(Integer) && count >= 0 } &&
  [changed_count, unmapped, unsupported].all? { |count| count.is_a?(Integer) && count >= 0 } &&
  counts[0] + counts[1] == counts[2] && counts[2] <= counts[3] && unsupported <= changed_count
abort "ActiveImpact impact summary has an invalid base" unless base.is_a?(String) && /\A[0-9a-f]{40}\z/.match?(base)
abort "ActiveImpact impact summary has an invalid recommendation" unless recommendation.is_a?(Hash) &&
  actions.include?(recommendation["action"]) && recommendation["reason_codes"].is_a?(Array) &&
  recommendation["reason_codes"].all? { |reason| reasons.include?(reason) } &&
  recommendation["reason_codes"].uniq == recommendation["reason_codes"]

codes = recommendation["reason_codes"]
unassessed = report.fetch("unassessed_paths", {"total" => 0})
gap = unassessed["total"] if unassessed.is_a?(Hash)
if report["complete"]
  abort "Contradictory impact summary" unless gap.eql?(0) && report.fetch("index_complete", true) == true &&
    (codes & %w[analysis_incomplete layout_incomplete unsupported_executable]).empty?
else
  scope = report["verification_scope"]
  rows = report.values_at("layout_omissions", "unmapped", "unassessed_paths", "unsupported")
  abort "ActiveImpact impact analysis is incomplete" unless report["index_complete"] == true &&
    rows.all? { |row| text_rows?(row) } && no_warnings?(report["warning_scope"]) &&
    gap.is_a?(Integer) && gap.between?(1, unsupported) && counts[4].zero? && unmapped.zero? &&
    report["layout_omissions"]["total"].zero? && scope.is_a?(Hash) &&
    valid_rows?(scope["changes"]) && text_rows?(scope["limitations"]) && scope["limitations"]["total"] == 1 &&
    [true, false].include?(scope["recommend_full_suite"]) && [true, false].include?(report["near_full"])
  if unsupported_summary["omitted"].zero? && (unassessed["examples"] - unsupported_summary["examples"]).any?
    abort "Unassessed paths conflict with unsupported inputs"
  end
  expected = %w[unsupported_executable analysis_incomplete]
  expected << "no_targets" if counts[2].zero?
  expected << "near_full" if report["near_full"]
  expected << "shared_setup" if scope["recommend_full_suite"]
  full = report["near_full"] || scope["recommend_full_suite"]
  abort "Inconsistent incomplete impact recommendation" unless codes.sort == expected.sort &&
    recommendation["action"] == (full ? "full_suite" : "manual_review")
  puts "ActiveImpact analysis incomplete. #{gap} unassessed executable paths require manual review and the full suite."
end

puts "ActiveImpact: base=#{base}; changed=#{changed_count}; #{counts[2]}/#{counts[3]} specs selected " \
  "(#{counts[0]} direct, #{counts[1]} additional); " \
  "#{unmapped} unmapped, #{unsupported} unsupported, #{counts[4]} warnings; " \
  "recommendation=#{recommendation["action"]}#{": #{recommendation["reason_codes"].join(",")}" unless recommendation["reason_codes"].empty?}."
