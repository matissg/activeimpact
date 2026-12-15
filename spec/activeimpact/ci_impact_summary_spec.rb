# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require_relative "../support/repository"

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

  context "with checkout CLI output" do
    include_context "a Git project"

    def impact
      output, error, status = cli("impact", "--base", "HEAD", "--explain", "--json", "--summary")
      expect(status).to be_success, error
      output
    end

    it "keeps executable gaps visible while allowing the mandatory suite" do
      write("lib/item.rb", "class Item; end")
      write("spec/item_spec.rb")
      expect(validate(impact).last).to be_success
      write("tools/private-path.rb", "puts :example")
      raw = impact
      expect(JSON.parse(raw)).to include("complete" => false, "warning_count" => 0)
      output, error, status = validate(raw)
      expect(status).to be_success, error
      expect(output).to include("incomplete", "1 unassessed", "manual review", "full suite")
      expect(output).not_to include("private-path")
      write("lib/broken.rb", "class Broken")
      expect(validate(impact).last).not_to be_success
    end

    it "rejects unexplained, contradictory or mixed gaps" do
      write("scripts/report.rb")
      report = JSON.parse(impact)
      expect(validate(JSON.generate(report)).last).to be_success
      invalid = [
        {"complete" => true}, {"index_complete" => false}, {"warning_count" => 1},
        {"layout_omissions" => {"total" => 1}}, {"unmapped" => {"total" => 1}},
        {"unassessed_paths" => nil}, {"unsupported" => {"total" => 0}},
        {"unassessed_paths" => report["unassessed_paths"].merge("examples" => ["missing.rb"])},
        {"warning_scope" => report["warning_scope"].merge("other_count" => 1)},
        {"verification_scope" => report["verification_scope"].merge("limitations" => {
          "total" => 1, "omitted" => 0, "examples" => [nil]
        })},
        {"recommendation" => report["recommendation"].merge("action" => "selected_targets")},
        {"recommendation" => report["recommendation"].merge("reason_codes" => ["run-shell"])},
        {"recommendation" => report["recommendation"].merge("reason_codes" => ["analysis_incomplete"])}
      ]
      invalid.each do |change|
        expect(validate(JSON.generate(report.merge(change))).last).not_to be_success, change.inspect
      end
    end
  end
end
