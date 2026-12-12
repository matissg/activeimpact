# frozen_string_literal: true

require_relative "../support/repository"

RSpec.describe "activeimpact check-size" do
  include_context "a Git project"
  let(:path) { "app/models/example.rb" }

  def check(base = "HEAD", *args)
    output, error, status = cli("check-size", "--base", base, *args)
    expect(status.success?).to eq(error.empty?), output + error
    error
  end

  def method_source(length, name = "perform")
    "def #{name}\n# comment\n\n#{"work\n" * length}end\n"
  end

  it "accepts exact limits and ignores comments, blank lines, specs and namespace wrappers" do
    write(path, "module Outer\nclass Example\n#{method_source(15)}#{"attr_reader :x\n" * 133}end\nend\n")
    write("spec/example_spec.rb", method_source(16))
    expect(check).to be_empty
  end

  it "checks staged and untracked methods, classes and modules including paths with spaces" do
    write(path, "class Example\n#{method_source(16, "self.run")}#{"work\n" * 133}end\n")
    git("add", path)
    write("lib/a file.rb", "module Shared\n#{"work\n" * 151}end\n")
    expect(check).to include("Example.run has 16", "Example has 151", "lib/a file.rb:1: Shared has 151")
  end

  it "permits shrinking large code but rejects growth independently per owner and method" do
    write(path, "class Example\n#{method_source(22)}#{"work\n" * 150}end\n")
    commit
    write(path, "class Example\n#{method_source(21)}#{"work\n" * 150}end\n")
    expect(check).to be_empty
    write(path, "class Example\n#{method_source(23)}end\nclass Other\n#{method_source(17)}end\n")
    expect(check).to include("Example#perform has 23", "allowed here 22", "Other#perform has 17")
    write(path, "class Example\n#{method_source(20)}#{"work\n" * 153}end\n")
    expect(check).to include("Example has 175", "allowed here 174")
  end

  it "checks the entire committed change against the chosen base, ignoring deleted files" do
    base = git("rev-parse", "HEAD")
    write(path, method_source(16))
    commit
    write("README.md", "Notes")
    commit
    expect(check(base)).to include("perform has 16")
    File.delete(File.join(@root, path))
    expect(check(base)).to be_empty
  end

  it "preserves a renamed file's allowance and charges new definitions separately" do
    write(path, method_source(22))
    commit
    git("mv", path, "app/models/moved.rb")
    expect(check).to be_empty
    write("app/models/moved.rb", method_source(22) + method_source(16))
    expect(check).to include("perform has 16")
  end

  it "distinguishes nested, absolute and singleton definitions with configurable limits" do
    write(path, "module Outer\nclass ::Example\nclass << self\n#{method_source(3)}end\nend\nend")
    expect(check("HEAD", "--method-limit", "2")).to include("Example.perform has 3", "limit 2")
    expect(check("HEAD", "--type-limit", "3")).to include("Example has 7")
  end

  it "fails closed on syntax errors, invalid limits and unavailable history" do
    write(path, "class Incomplete")
    expect(check).to include(path)
    expect(check("missing-base")).to include("missing-base")
    expect(check("HEAD", "--method-limit", "0")).to include("positive")
  end

  it "excludes the signature and closing end from method-level rescue and ensure" do
    write(path, "def run\n  call\nrescue\n  failed\nensure\n  cleanup\nend")
    expect(check("HEAD", "--method-limit", "5")).to be_empty
    expect(check("HEAD", "--method-limit", "4")).to include("run has 5 lines")
  end
end
