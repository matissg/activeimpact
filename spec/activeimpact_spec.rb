# frozen_string_literal: true

require "open3"
require "tmpdir"

RSpec.describe ActiveImpact do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  def write(name, source)
    path = File.join(@dir, name)
    File.write(path, source)
    path
  end

  def cli(*args)
    Open3.capture3(RbConfig.ruby, "-Ilib", "exe/activeimpact", *args)
  end

  it "counts nested definitions without executing the source" do
    file = write("sample.rb", <<~RUBY_SOURCE)
      raise "must not run"
      module Outer
        class Example
          def self.call = 1
          def work = 2
        end
      end
    RUBY_SOURCE
    expect(described_class.scan(file)).to eq([ActiveImpact::FileStats.new(file, 7, 1, 1, 2)])
  end

  it "sorts Ruby files by descending line count and breaks ties by path" do
    Dir.mkdir(File.join(@dir, "nested"))
    small = write("a.rb", "# def ignored")
    empty = write("z.rb", "")
    other = write("b.rb", "nil\n")
    large = write("nested/c.rb", "class C\nend\n")
    write("notes.txt", "ignored")
    rows = described_class.scan(@dir)
    expect(rows.map(&:path)).to eq([large, small, other, empty])
    expect(rows.map(&:lines)).to eq([2, 1, 1, 0])
  end

  it "prints the prerelease version" do
    output, _, status = cli("version")
    expect(status).to be_success
    expect(output.strip).to eq(ActiveImpact::VERSION)
  end

  it "reports physical lines and definition counts in a tab-separated table" do
    file = write("a file.rb", "class Example\nend")
    output, _, status = cli("scan", file)
    expect(status).to be_success
    expect(output.lines.last.chomp.split("\t")).to eq(["2", "1", "0", "0", file])
  end

  it "fails on invalid Ruby without printing a misleading partial inventory" do
    file = write("broken.rb", "class Broken")
    output, error, status = cli("scan", @dir)
    expect(status).not_to be_success
    expect(error).to include(file)
    expect(output).to be_empty
  end

  it "rejects a missing path and unsupported commands" do
    expect(cli("scan", File.join(@dir, "missing")).last).not_to be_success
    expect(cli("delete").last).not_to be_success
  end
end
