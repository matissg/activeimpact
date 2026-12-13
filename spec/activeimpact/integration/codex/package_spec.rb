# frozen_string_literal: true

require "json"
require "rubygems/package"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"
require_relative "../../../support/repository"

RSpec.describe "ActiveImpact Codex example packaging" do
  include_context "a local project"

  it "ships the documented adapter and hook configuration in the gem" do
    root = File.expand_path("../../../../", __dir__)
    specification = Dir.chdir(root) { Gem::Specification.load(File.join(root, "activeimpact.gemspec")) }
    hooks = JSON.parse(File.read(File.join(root, "examples/codex/v1/hooks.json")))

    Dir.mktmpdir("activeimpact-package-") do |directory|
      output = StringIO.new
      previous, $stdout = $stdout, output
      path = File.join(directory, "activeimpact.gem")
      Gem::Package.build(specification, true, false, path)
      packaged = Gem::Package.new(path).spec.files

      expect(packaged).to include("examples/codex/README.md", "examples/codex/v1/hooks.json",
        "examples/codex/v1/session_start.rb", "examples/codex/v1/task_start.rb",
        "examples/codex/v1/permission_request.rb", "examples/codex/v1/stop.rb",
        "examples/codex/v1/interrupt.rb", "lib/activeimpact/integration/codex/permission_request.rb",
        "lib/activeimpact/integration/codex/task_start.rb",
        "lib/activeimpact/integration/codex/interrupt.rb", "lib/activeimpact/integration/codex/stop.rb")
      expect(hooks.fetch("hooks").keys).to include("PermissionRequest")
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

  it "keeps task and Stop hooks quiet with fixed fallbacks when the gem is unavailable" do
    task_start = File.expand_path("../../../../examples/codex/v1/task_start.rb", __dir__)
    permission_request = File.expand_path("../../../../examples/codex/v1/permission_request.rb", __dir__)
    stop = File.expand_path("../../../../examples/codex/v1/stop.rb", __dir__)
    interrupt = File.expand_path("../../../../examples/codex/v1/interrupt.rb", __dir__)
    env = {"ACTIVEIMPACT_CODEX_STOP_HOOKS" => "1", "ACTIVEIMPACT_CODEX_STOP_SCOPE" => "implementation",
           "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION" => "1", "RUBYOPT" => nil, "BUNDLE_GEMFILE" => nil}

    [
      [task_start, {hook_event_name: "UserPromptSubmit", permission_mode: "acceptEdits"},
        "{\"systemMessage\":\"ActiveImpact is unavailable; this implementation turn has no verified scope.\"}\n"],
      [permission_request, {hook_event_name: "PermissionRequest", permission_mode: "acceptEdits"},
        "{\"systemMessage\":\"ActiveImpact is unavailable; this permission request was not recorded.\"}\n"],
      [stop, {hook_event_name: "Stop", permission_mode: "acceptEdits"},
        "{\"systemMessage\":\"ActiveImpact is unavailable; no continuation was requested.\"}\n"],
      [interrupt, {hook_event_name: "Interrupt", permission_mode: "acceptEdits"}, ""]
    ].each do |script, payload, expected|
      output, error, status = Open3.capture3(env, RbConfig.ruby, "--disable-gems", script,
        chdir: @root, stdin_data: JSON.generate(payload))
      expect([output, error, status.success?]).to eq([expected, "", true])
    end
  end

  def hook_event(directory)
    {hook_event_name: "SessionStart", source: "startup", session_id: "missing-gem-test",
     cwd: directory, permission_mode: "default"}
  end
end
