# frozen_string_literal: true

require "json"

begin
  report = JSON.parse($stdin.read)
rescue JSON::ParserError
  abort "ActiveImpact returned malformed JSON"
end

abort "ActiveImpact impact analysis is incomplete" unless report.is_a?(Hash) &&
  report["schema_version"] == 1 && report["command"] == "impact" && report["complete"] == true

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
  [changed_count, unmapped, unsupported].all? { |count| count.is_a?(Integer) && count >= 0 }
abort "ActiveImpact impact summary has an invalid base" unless base.is_a?(String) && /\A[0-9a-f]{40}\z/.match?(base)
abort "ActiveImpact impact summary has an invalid recommendation" unless recommendation.is_a?(Hash) &&
  actions.include?(recommendation["action"]) && recommendation["reason_codes"].is_a?(Array) &&
  recommendation["reason_codes"].all? { |reason| reasons.include?(reason) }

puts "ActiveImpact: base=#{base}; changed=#{changed_count}; #{counts[2]}/#{counts[3]} specs selected " \
  "(#{counts[0]} direct, #{counts[1]} additional); " \
  "#{unmapped} unmapped, #{unsupported} unsupported, #{counts[4]} warnings; " \
  "recommendation=#{recommendation["action"]}#{": #{recommendation["reason_codes"].join(",")}" unless recommendation["reason_codes"].empty?}."
