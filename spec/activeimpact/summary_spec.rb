# frozen_string_literal: true

require "activeimpact/audit"
require "activeimpact/cli"
require "activeimpact/verification/spec_plan"
require_relative "../support/repository"

RSpec.describe "Summary JSON" do
  include_context "a Git project"

  def json(*args)
    output, error, status = cli(*args, "--json")
    expect(status).to be_success, error
    expect(error).to be_empty
    JSON.parse(output)
  end

  it "validates flags and rejects a summary baseline before creating any outputs" do
    invalid_commands = [
      %w[snapshot --summary --save unused/before.json],
      %w[inspect lib/example.rb --summary],
      %w[plan --json --summary --verbose],
      %w[impact --summary --json --format markdown],
      %w[verify --summary]
    ]
    invalid_commands.each do |args|
      output, error, status = cli(*args)
      expect(status).not_to be_success
      expect(output).to be_empty
      expect(error).to match(/--summary|--format and --json/)
    end
    expect(File).not_to exist(File.join(@root, "unused"))
    write("summary.json", JSON.generate(json("snapshot", "--summary")))
    [%w[snapshot --save unused/before.json], %w[audit --output unused/reports]].each do |args|
      output, error, status = cli(*args, "--compare", "summary.json")
      expect(status).not_to be_success
      expect(output).to be_empty
      expect(error).to include("Incompatible architecture snapshot")
      expect(File).not_to exist(File.join(@root, "unused"))
    end
  end

  it "compares a relationship outside the display limit of a saved summary" do
    write("app/models/owner.rb", "class Owner; end")
    write("app/services/replacement.rb", "class Replacement; end")
    7.times do |i|
      write("app/interactions/domain_#{i}/operation.rb", "class Operation#{i}; def call; Owner.new; end; end")
    end
    snapshot = json("snapshot", "--summary", "--save", "baseline.json")
    expect(snapshot.dig("counts", "relationships")).to eq(7)
    expect(snapshot.fetch("review_leads").fetch("examples").size).to be <= 5
    saved = JSON.parse(File.read(File.join(@root, "baseline.json")))
    expect(saved.fetch("relationships").last).to include("from" => "app/interactions/domain_6")
    expect(saved.fetch("totals")).to eq(snapshot.fetch("totals"))

    write("app/interactions/domain_6/operation.rb", "class Operation6; def call; Replacement.new; end; end")
    6.times do |i|
      write("app/interactions/domain_#{i}/operation.rb", "class Operation#{i}; def call; Owner.new; end; end\n# longer")
    end
    full = json("snapshot", "--compare", "baseline.json")
    summary = json("snapshot", "--compare", "baseline.json", "--summary").fetch("comparison")
    expect(summary.dig("relationships", "added", "examples", 0)).to include(
      "from" => "app/interactions/domain_6", "to" => "app/services", "current_example" => "app/interactions/domain_6/operation.rb"
    )
    expect(summary.dig("relationships", "removed", "examples", 0)).to include("to" => "app/models")
    expect(summary.dig("changed_groups", "omitted")).to be > 0
    expect(summary.dig("changed_groups", "total")).to eq(full.dig("comparison", "groups").count { |_name, row| row.fetch("changed") })
  end

  it "reuses identical fallback target sets without expanding full evidence in summary mode" do
    30.times { |index| write("spec/services/flow_#{index}_spec.rb") }
    commit
    10.times { |index| write("app/services/service_#{index}.rb", "class Service#{index}; end") }
    full = json("impact", "--explain")
    expected = full.slice("selected_count", "eligible_spec_count", "overlap_count", "fallback_count", "recommendation")
    expect(full.fetch("fallback_causes").map { |row| row.fetch("unique_contribution") }).to eq([30] + [0] * 9)
    expect(full.fetch("selection_evidence").values.map(&:size).uniq).to eq([10])
    expect_any_instance_of(ActiveImpact::Verification::SpecPlan).not_to receive(:selection_evidence)
    expect(ActiveImpact::Audit::Index).to receive(:new).once.and_call_original
    output = StringIO.new
    allow($stdout).to receive(:puts) { |value| output.puts(value) }
    Dir.chdir(@root) do
      expect(ActiveImpact::CLI.new.run(%w[plan --json --summary])).to eq(0)
      expect(ActiveImpact::CLI.new.run(%w[impact --explain --json --summary])).to eq(0)
    end
    plain, explained = output.string.lines.map { |line| JSON.parse(line) }
    expect(plain).to include(expected)
    expect(explained).to include(expected)
    expect(explained.dig("targets", "examples", 0, "reasons")).to include("total" => 10, "omitted" => 5)
    expect(output.string.bytesize).to be < JSON.generate(full).bytesize / 4
  end
end
