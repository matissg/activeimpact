# frozen_string_literal: true

require "json"
require_relative "../support/repository"

RSpec.describe "Reliability of review evidence" do
  include_context "a Git project"

  it "does not report a removed dependency when a directory cannot be read" do
    write("app/models/account.rb", "class Account; end\n")
    file = write("app/services/billing/change.rb", "class Change; def call = Account.new; end\n")
    directory = File.dirname(file)
    expect(cli("snapshot", "--save", "before.json").last).to be_success
    File.chmod(0, directory)
    skip "user can read a mode-000 directory" if File.readable?(directory)

    stdout, stderr, status = cli("snapshot", "--compare", "before.json", "--json", "--summary", "--save", "after.json")
    expect(status).not_to be_success
    expect(stdout).to be_empty
    expect(stderr).to include("app/services/billing")
    expect(File).not_to exist(File.join(@root, "after.json"))
  ensure
    File.chmod(0o700, directory) if directory
  end

  it "distinguishes an inaccessible spec directory from an empty selection" do
    file = write("spec/models/inner/record_spec.rb")
    directory = File.dirname(file)
    commit
    File.chmod(0, directory)
    skip "user can read a mode-000 directory" if File.readable?(directory)

    stdout, stderr, status = cli("plan", "--json")
    expect(status).not_to be_success
    expect(stdout).to be_empty
    expect(stderr).to include("spec/models/inner")
  ensure
    File.chmod(0o700, directory) if directory
  end

  it "keeps dynamically computed receiver expressions out of exported names" do
    path = "lib/sample.rb"
    write(path, <<~SOURCE)
      class << adapter("example-literal")
        def run
          return if ready?
        end
      end
      def (adapter("example-literal")).save = true
      class adapter("example-literal")::Job
        def call = 1
      end
      def client.ping = true
      class Example
        def self.run = true
      end
    SOURCE

    summary, error, status = cli("snapshot", "--json", "--summary", "--save", "before.json")
    expect(status).to be_success, error
    saved = File.read(File.join(@root, "before.json"))
    inspection, error, status = cli("inspect", path, "--json", "--summary")
    expect(status).to be_success, error
    expect(JSON.parse(inspection).fetch("methods").fetch("total")).to eq(5)
    expect(inspection).to include("Example.run", "client.ping")
    [summary, saved, inspection].each { |text| expect(text).not_to include("example-literal") }
  end

  it "retains non-ASCII baseline paths when a helper and its require are both removed" do
    options = write(".rspec", "--require īpašs\n")
    helper = write("spec/īpašs.rb")
    commit
    File.write(options, "# removed a helper\n")
    File.delete(helper)
    stdout, error, status = cli("plan", "--json")
    expect(status).to be_success, error
    expect(JSON.parse(stdout).dig("verification_scope", "changes")).to include(
      hash_including("path" => "spec/īpašs.rb", "kind" => "rspec_require")
    )
  end
end
