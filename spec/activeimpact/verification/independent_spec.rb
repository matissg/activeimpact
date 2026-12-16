# frozen_string_literal: true

require "bundler"
require "digest"
require "json"
require_relative "../../support/repository"

RSpec.describe "Independent bundle verification" do
  include_context "a Git project"

  around do |example|
    Dir.mktmpdir do |dir|
      @record = File.join(dir, "bundle")
      @receipt = File.join(dir, "receipt.json")
      gem_home = Gem.dir
      Bundler.with_unbundled_env do
        ENV["GEM_HOME"] = gem_home
        example.run
      end
    end
  end

  def bundle_at(prefix)
    file = write("#{prefix}Gemfile", <<~GEMS)
      source "https://rubygems.org"
      gem "rspec-core"
      gem "rspec-expectations"
    GEMS
    _, error, status = Open3.capture3({"BUNDLE_FROZEN" => nil}, "bundle", "lock", "--local", chdir: File.dirname(file))
    expect(status).to be_success, error
    file
  end

  before do
    @parent = bundle_at("")
    @nested = bundle_at("store/")
    write("store/config/application.rb")
    write("store/app/models/quote.rb", "class Quote; end")
    write("store/spec/models/quote_spec.rb", <<~SPEC)
      RSpec.describe "store" do
        it "uses its own Gemfile" do
          File.write(ENV.fetch("BUNDLE_RECORD"), Bundler.default_gemfile.to_s)
          expect(Bundler.default_gemfile.to_s).to eq(File.expand_path("../../Gemfile", __dir__))
        end
      end
    SPEC
    commit
    write("store/app/models/quote.rb", "class Quote; CURRENCY = :usd; end")
  end

  def verify_parent(count, *options)
    args = ["--base", "HEAD", "--impact", "--receipt", @receipt, *options]
    env = {"BUNDLE_GEMFILE" => @parent, "BUNDLE_RECORD" => @record}
    output, error, status = cli("verify", *args, env: env)
    expect(File.exist?(@record)).to be(false), output + error
    expect(status.exitstatus).to eq(2)
    expect(error).to include("independent", "bundle")
    receipt = JSON.parse(File.read(@receipt))
    expect(receipt.dig("targets", "count")).to eq(count)
    expect(receipt.dig("rspec", "status")).to eq("skipped")
    expect(receipt.dig("hooks", "preparation", "status")).to eq("skipped")
    expect(receipt["result"]).to eq("skipped")
    check_evidence(args, env)
    receipt
  end

  def check_evidence(args, env)
    proof, error, status = cli("evidence", *args, "--json", env: env)
    expect(status.exitstatus).to eq(2), error
    expect(JSON.parse(proof)).to include("status" => "review_required", "reason_codes" => ["scope_limitations"])
    expect(JSON.parse(proof).dig("evidence", "receipt", "status")).to eq("insufficient")
  end

  it "runs in store independently and refuses execution from its parent" do
    output, error, status = Open3.capture3({"BUNDLE_RECORD" => @record}, "bundle", "exec", "rspec",
      "spec/models/quote_spec.rb", chdir: File.join(@root, "store"))
    expect(status).to be_success, output + error
    expect(File.read(@record)).to eq(@nested)
    File.unlink(@record)
    receipt = verify_parent(1)

    # Even a complete passing receipt from an older runner cannot prove the bundle.
    digest = Digest::SHA256.hexdigest("store/spec/models/quote_spec.rb")
    receipt["result"] = "passed"
    receipt["rspec"].merge!("status" => "passed", "exit_status" => 0)
    receipt["rspec"]["execution"].merge!("status" => "complete", "complete" => true, "dry_run" => false,
      "reason" => nil, "files_to_run" => [digest], "targets" => [
        {sha256: digest, defined: 1, started: 1, passed: 1, failed: 0, pending: 0}
      ])
    File.write(@receipt, JSON.generate(receipt))
    check_evidence(["--base", "HEAD", "--impact", "--receipt", @receipt], {"BUNDLE_GEMFILE" => @parent})
  end

  it "blocks the whole mixed selection before system preparation" do
    write("spec/system/parent_spec.rb", 'File.write(ENV.fetch("BUNDLE_RECORD"), "parent")')
    File.chmod(0o755, write("bin/setup-test", "#!/bin/sh\necho prepared > \"$BUNDLE_RECORD\"\n"))
    verify_parent(2, "--prepare", "bin/setup-test")
  end
end
