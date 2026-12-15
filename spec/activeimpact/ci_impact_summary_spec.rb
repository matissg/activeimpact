# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

RSpec.describe "CI impact summary validation" do
  let(:summary) do
    {
      schema_version: 1,
      command: "impact",
      complete: true,
      base: "a" * 40,
      changed_count: 5,
      direct_count: 1,
      additional_count: 2,
      selected_count: 3,
      eligible_spec_count: 10,
      warning_count: 0,
      unmapped: {total: 2, examples: ["::warning::private-path"]},
      unsupported: {total: 1},
      recommendation: {action: "selected_targets", reason_codes: []}
    }
  end

  def validate(input)
    script = File.expand_path("../../bin/agent/validate_impact_summary.rb", __dir__)
    Open3.capture3(RbConfig.ruby, script, stdin_data: input)
  end

  it "prints counts and a fixed recommendation without rendering paths" do
    output, error, status = validate(JSON.generate(summary))

    expect(status).to be_success, error
    expect(output).to include("base=#{"a" * 40}", "changed=5", "3/10 specs selected", "2 unmapped", "recommendation=selected_targets")
    expect(output).not_to include("private-path")
  end

  it "rejects malformed and incomplete results" do
    _, malformed_error, malformed_status = validate("{")
    _, incomplete_error, incomplete_status = validate(JSON.generate(summary.merge(complete: false)))

    expect(malformed_status).not_to be_success
    expect(malformed_error).to include("malformed JSON")
    expect(incomplete_status).not_to be_success
    expect(incomplete_error).to include("incomplete")
  end

  it "rejects unknown actions and invalid counts" do
    _, _, action_status = validate(JSON.generate(summary.merge(recommendation: {action: "run-shell", reason_codes: []})))
    _, _, count_status = validate(JSON.generate(summary.merge(selected_count: -1)))
    _, _, scope_status = validate(JSON.generate(summary.merge(unmapped: "bad")))
    _, _, base_status = validate(JSON.generate(summary.merge(base: "invalid")))

    expect(action_status).not_to be_success
    expect(count_status).not_to be_success
    expect(scope_status).not_to be_success
    expect(base_status).not_to be_success
  end

  it "accepts the known inventory gap reasons and rejects unknown reasons" do
    known, _, known_status = validate(JSON.generate(summary.merge(
      recommendation: {action: "manual_review", reason_codes: %w[analysis_incomplete layout_incomplete unmapped_sources unsupported_executable]}
    )))
    _, unknown_error, unknown_status = validate(JSON.generate(summary.merge(
      recommendation: {action: "manual_review", reason_codes: ["run-shell"]}
    )))

    expect(known_status).to be_success, known + unknown_error
    expect(unknown_status).not_to be_success
  end
end
