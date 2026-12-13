# frozen_string_literal: true

require "json"
require "rubygems/package"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"

RSpec.describe "ActiveImpact Codex example packaging" do
  it "ships the documented adapter and hook configuration in the gem" do
    root = File.expand_path("../../../../", __dir__)
    specification = Dir.chdir(root) { Gem::Specification.load(File.join(root, "activeimpact.gemspec")) }

    Dir.mktmpdir("activeimpact-package-") do |directory|
      output = StringIO.new
      previous, $stdout = $stdout, output
      path = File.join(directory, "activeimpact.gem")
      Gem::Package.build(specification, true, false, path)
      packaged = Gem::Package.new(path).spec.files

      expect(packaged).to include("examples/codex/README.md", "examples/codex/v1/hooks.json",
        "examples/codex/v1/session_start.rb")
    ensure
      $stdout = previous
    end
  end

  it "continues with a clear fallback when the ActiveImpact gem is unavailable" do
    adapter = File.expand_path("../../../../examples/codex/v1/session_start.rb", __dir__)
    Dir.mktmpdir("activeimpact-no-gem-") do |directory|
      input = JSON.generate(hook_event(directory))
      output, error, status = Open3.capture3({"ACTIVEIMPACT_CODEX_SESSION_HOOKS" => "1", "RUBYOPT" => nil,
        "BUNDLE_GEMFILE" => nil}, RbConfig.ruby, "--disable-gems", adapter, chdir: directory, stdin_data: input)

      expect([output, error, status.success?]).to eq([
        "{\"systemMessage\":\"ActiveImpact is unavailable; session context was not loaded.\"}\n", "", true
      ])
    end
  end

  def hook_event(directory)
    {hook_event_name: "SessionStart", source: "startup", session_id: "missing-gem-test",
     cwd: directory, permission_mode: "default"}
  end
end
