# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

RSpec.shared_context "a local project" do
  around do |example|
    Dir.mktmpdir do |dir|
      @root = File.realpath(dir)
      example.run
    end
  end

  def write(path, content = "")
    file = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.binwrite(file, content)
    file
  end

  def cli(*args, env: {})
    Open3.capture3({"ACTIVEIMPACT_BASE" => nil, "SPEC_OPTS" => nil}.merge(env), RbConfig.ruby, "-I#{File.expand_path("../../lib", __dir__)}",
      File.expand_path("../../exe/activeimpact", __dir__), *args, chdir: @root)
  end
end

RSpec.shared_context "a Git project" do
  include_context "a local project"

  before do
    git("init", "--quiet", "-b", "main")
    git("config", "user.name", "Offline test")
    git("config", "user.email", "offline@example.test")
    commit
  end

  def git(*args)
    output, error, status = Open3.capture3("git", *args, chdir: @root)
    raise error unless status.success?
    output.strip
  end

  def commit
    git("add", ".")
    git("commit", "--quiet", "--allow-empty", "-m", "Fixture")
    git("rev-parse", "HEAD")
  end
end
