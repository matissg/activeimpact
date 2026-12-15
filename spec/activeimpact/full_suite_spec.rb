# frozen_string_literal: true

require "json"
require "shellwords"
require_relative "../support/repository"

RSpec.describe "Contributor Rake tasks" do
  include_context "a Git project"

  before do
    source = File.expand_path("../..", __dir__)
    %w[Gemfile Gemfile.lock activeimpact.gemspec lib/activeimpact/version.rb Rakefile .rspec
      bin/agent/parallel_rspec.rb bin/agent/parallel_rspec_progress_formatter.rb].each do |path|
      write(path, File.read(File.join(source, path)))
    end
    write("spec/spec_helper.rb", <<~RUBY)
      require_relative "../bin/agent/parallel_rspec"
      LOADED = true
    RUBY
    write("spec/visible_spec.rb", 'RSpec.describe("Visible", :fast) { it { expect(LOADED).to be(true) } }')
    write("spec/hidden_spec.rb", 'RSpec.describe("Hidden") { it { expect(1).to eq(2) } }')
    commit
  end

  def rake(*tasks, workers: "3", options: nil)
    env = {"BUNDLE_GEMFILE" => File.join(@root, "Gemfile"), "SPEC" => nil, "SPEC_OPTS" => options,
           "ACTIVEIMPACT_RSPEC_WORKERS" => workers, "ACTIVEIMPACT_RSPEC_SEED" => "1234"}
    Open3.capture2e(env, "bundle", "exec", "rake", *tasks, chdir: @root)
  end

  def expect_rejection(output, status)
    expect(status.exitstatus).to eq(1), output
    expect(output).to include("unfiltered full suite", "bundle exec rake spec")
    expect(output).not_to include("Running ", "examples,", "example,")
  end

  it "rejects RSpec filters and dry runs before discovery in both project files" do
    ["--tag fast", "-tfast", "-eVisible", "-E Visible", "-t ~fast", "--dry-run",
      "--exclude-pattern **/hidden_spec.rb", "-P**/visible_spec.rb", "-n", "--example=Missing"].each do |option|
      write(".rspec-local", option)
      expect_rejection(*rake)
    end
    write(".rspec-local", "")
    write(".rspec", "-EVisible")
    expect_rejection(*rake)
    expect_rejection(*rake(workers: "1"))
  end

  it "requires explicit focus for SPEC_OPTS and keeps focused tasks serial" do
    expect_rejection(*rake(options: "-e Visible"))
    output, status = rake("spec", options: "-e Visible")
    expect(status).to be_success, output
    expect(output).to include("Focused", "1 example, 0 failures")
    output, status = rake("spec", "SPEC=spec/visible_spec.rb")
    expect(status).to be_success, output
    expect(output).to include("Focused", "1 example, 0 failures")
  end

  it "applies SPEC_OPTS display settings only to the outer suite" do
    write("spec/hidden_spec.rb", 'RSpec.describe("Nested") { it { expect(ENV["SPEC_OPTS"]).to be_nil } }')
    report = File.join(@root, "results.json")
    output, status = rake("full_spec", options: "--format json --out #{report.shellescape}")

    expect(status).to be_success, output
    expect(JSON.parse(File.read(report))["summary"]).to include("example_count" => 2, "failure_count" => 0)
  end

  it "keeps setup, display and seed options and fails on the unfiltered example" do
    write(".rspec-local", "# display\n-fp --no-color --seed 12\n")
    %w[1 3].each do |workers|
      output, status = rake(workers: workers)
      expect(status.exitstatus).to eq(1), output
      expect(output).to include("2 examples, 1 failure", "hidden_spec.rb")
      expect(output).not_to include("already initialized constant")
    end
  end

  it "rejects a full run with files but no examples" do
    write("spec/visible_spec.rb")
    write("spec/hidden_spec.rb")
    %w[1 3].each do |workers|
      output, status = rake(workers: workers)
      expect(status.exitstatus).to eq(1), output
      expect(output).to match(/no examples|0 examples/i)
    end
  end
end
