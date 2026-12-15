# frozen_string_literal: true

require "json"
require "digest"
require "stringio"
require "time"
require "tmpdir"
require "activeimpact/presentation/corrective_feedback"
require "activeimpact/integration/codex/task_start"
require "activeimpact/integration/codex/session_start"
require_relative "../../../support/repository"

RSpec.describe ActiveImpact::Integration::Codex::SessionStart do
  include_context "a Git project"

  before { @state_root = Dir.mktmpdir("activeimpact-codex-") }
  after { FileUtils.remove_entry(@state_root) }

  def event(source: "startup", session_id: "session-1", root: @root, permission_mode: "default")
    {hook_event_name: "SessionStart", source: source, session_id: session_id, cwd: root,
     permission_mode: permission_mode}
  end

  def invoke(payload, enabled: true, root: @root, temp_root: @state_root)
    input, output = StringIO.new(JSON.generate(payload)), StringIO.new
    env = {"ACTIVEIMPACT_CODEX_SESSION_HOOKS" => (enabled ? "1" : nil), "ACTIVEIMPACT_BASE" => "HEAD"}
    status = described_class.new(input: input, output: output, env: env, temp_root: temp_root).run
    [status, output.string.empty? ? nil : JSON.parse(output.string)]
  end

  def state_files(root = @state_root)
    Dir.glob(File.join(root, "activeimpact", "codex", "v1", "**", "*.json"))
  end

  def invoke_task_start(session_id: "session-1", turn_id: "turn-1")
    payload = {hook_event_name: "UserPromptSubmit", permission_mode: "acceptEdits", session_id: session_id,
               turn_id: turn_id, cwd: @root, prompt: "ignored"}
    input, output = StringIO.new(JSON.generate(payload)), StringIO.new
    env = {"ACTIVEIMPACT_CODEX_STOP_HOOKS" => "1", "ACTIVEIMPACT_CODEX_STOP_SCOPE" => "implementation",
           "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION" => "1"}
    status = ActiveImpact::Integration::Codex::TaskStart.new(input: input, output: output, env: env,
      temp_root: @state_root).run
    [status, output.string.empty? ? nil : JSON.parse(output.string)]
  end

  it "captures a private baseline without booting the host application" do
    write(".activeimpact.yml", "version: 1\nlimits:\n  method: 15\n  type: 150\n")
    write("lib/item.rb", "Item = true\n")
    write("config/boot.rb", "raise 'Rails must not boot'\n")
    commands = []
    allow(Open3).to receive(:capture3).and_wrap_original do |original, *args, **options|
      commands << args.first
      original.call(*args, **options)
    end

    status, output = invoke(event)
    file = state_files.fetch(0)
    state = JSON.parse(File.read(file))

    expect([status, output]).to eq([0, nil])
    expect(commands.uniq).to eq(["git"])
    expect(state).to include("base" => git("rev-parse", "HEAD"), "pending_actions" => [])
    expect(state.fetch("start_identity_digest")).to match(/\A[0-9a-f]{64}\z/)
    expect(state.fetch("policy_digest")).to match(/\A[0-9a-f]{64}\z/)
    expect(File.stat(file).mode & 0o777).to eq(0o600)
    expect(File.stat(File.dirname(file)).mode & 0o777).to eq(0o700)
    expect(File.realpath(file)).not_to start_with("#{@root}/")
  end

  it "stays quiet unless an enabled non-read-only project hook receives a supported event" do
    unconfigured = invoke(event, enabled: false)
    read_only = invoke(event(permission_mode: "plan"))
    unknown = invoke(event(source: "future"))
    unsupported_mode = invoke(event(permission_mode: "future"))
    empty_output = StringIO.new
    empty_input_status = described_class.new(input: StringIO.new, output: empty_output,
      env: {"ACTIVEIMPACT_CODEX_SESSION_HOOKS" => "1"}, temp_root: @state_root).run

    expect([unconfigured, read_only, unknown, unsupported_mode]).to all(eq([0, nil]))
    expect([empty_input_status, empty_output.string]).to eq([0, ""])
    expect(state_files).to be_empty
  end

  it "migrates a prior empty baseline without recapturing it" do
    invoke(event)
    path = state_files.fetch(0)
    saved = JSON.parse(File.read(path))
    saved.delete("active_turn_digest")
    saved.delete("pending_turn_digest")
    saved["schema_version"] = 1
    File.write(path, JSON.generate(saved))

    status, output = invoke_task_start
    migrated = JSON.parse(File.read(path))
    context = output.dig("hookSpecificOutput", "additionalContext")

    expect(status).to eq(0)
    expect(context).to include(saved.fetch("base"))
    expect(migrated).to include("schema_version" => 2, "base" => saved.fetch("base"),
      "start_identity_digest" => saved.fetch("start_identity_digest"),
      "policy_digest" => saved.fetch("policy_digest"), "active_turn_digest" => Digest::SHA256.hexdigest("turn-1"),
      "pending_turn_digest" => nil, "pending_actions" => [])
  end

  it "reports unavailable state without inventing a baseline" do
    missing = invoke(event(source: "resume"))
    invoke(event)
    path = state_files.fetch(0)
    File.write(path, "{")
    corrupt = invoke(event(source: "compact"))

    expect(missing.last.fetch("systemMessage")).to include("missing or expired")
    expect(corrupt.last.fetch("systemMessage")).to include("corrupt")
    expect(File.read(path)).to eq("{")
  end

  it "expires state and refuses storage inside the project" do
    invoke(event(session_id: "expired-session"))
    path = state_files.fetch(0)
    saved = JSON.parse(File.read(path))
    expired_at = Time.now.utc - 60
    saved["created_at"] = (expired_at - 60).iso8601(6)
    saved["expires_at"] = expired_at.iso8601(6)
    File.write(path, JSON.generate(saved))

    expired = invoke(event(source: "resume", session_id: "expired-session"))
    local_storage = invoke(event(session_id: "project-local"), temp_root: @root)

    expect(expired.last.fetch("systemMessage")).to include("missing or expired")
    expect(File).not_to exist(path)
    expect(local_storage.last.fetch("systemMessage")).to include("unavailable or corrupt")
    expect(state_files(@root)).to be_empty
  end

  it "rejects malformed actions without crashing or replacing them" do
    invoke(event)
    path = state_files.fetch(0)
    saved = JSON.parse(File.read(path))
    saved["pending_actions"] = [{"decision" => "review", "evidence_reference" => nil, "id" => "id",
                                 "instruction" => "instruction", "location" => nil, "next_check" => "check", "reason" => nil,
                                 "severity" => "advisory"}]
    contents = JSON.generate(saved)
    File.write(path, contents)

    status, output = invoke(event(source: "compact"))

    expect(status).to eq(0)
    expect(output.fetch("systemMessage")).to include("corrupt")
    expect(File.read(path)).to eq(contents)
  end

  it "falls back on malformed pending actions without changing the saved state" do
    invoke(event)
    path = state_files.fetch(0)
    original = JSON.parse(File.read(path))
    invalid_actions = [nil, false, 42, "actions", {}, [nil]]

    invalid_actions.each do |actions|
      saved = original.merge("pending_actions" => actions)
      set_pending_turn(saved) if actions.is_a?(Array)
      contents = JSON.generate(saved)
      File.write(path, contents)

      %w[resume compact].each do |source|
        status, output = invoke(event(source: source))
        expect(status).to eq(0)
        expect(output).to eq("systemMessage" => "ActiveImpact session state is unavailable or corrupt; the original baseline was not replaced.")
        expect(File.read(path)).to eq(contents)
      end
    end
  end

  it "recovers valid empty and populated action arrays without changing state" do
    invoke(event)
    path = state_files.fetch(0)
    saved = JSON.parse(File.read(path))
    expect(invoke(event(source: "resume"))).to eq([0, nil])
    action = {"id" => "ai-missing_verification-#{"a" * 16}", "reason" => "missing_verification",
              "decision" => "block", "severity" => "error", "location" => nil,
              "instruction" => "Run the verification required by the current recommendation before accepting this change.",
              "next_check" => "run_full_suite", "evidence_reference" => nil}
    populated = saved.merge("pending_actions" => [action])
    set_pending_turn(populated)
    contents = JSON.generate(populated)
    File.write(path, contents)

    %w[resume compact].each do |source|
      status, output = invoke(event(source: source))
      context = output.dig("hookSpecificOutput", "additionalContext")
      expect(status).to eq(0)
      expect(JSON.parse(context.split("\n", 2).last)).to eq([action])
      expect(File.read(path)).to eq(contents)
    end
  end

  it "rejects pending actions whose turn digest differs from the active turn" do
    invoke(event)
    path = state_files.fetch(0)
    saved = JSON.parse(File.read(path)).merge("pending_actions" => [{"invalid" => true}])
    saved["active_turn_digest"] = "a" * 64
    saved["pending_turn_digest"] = "b" * 64
    contents = JSON.generate(saved)
    File.write(path, contents)

    status, output = invoke(event(source: "resume"))

    expect(status).to eq(0)
    expect(output).to eq("systemMessage" => "ActiveImpact session state is unavailable or corrupt; the original baseline was not replaced.")
    expect(File.read(path)).to eq(contents)
  end

  it "rejects oversized, linked, and non-private state files" do
    invalidators = {
      oversized: ->(path, _root) {
        File.write(path, " " * 16_385)
        File.chmod(0o600, path)
      },
      linked: ->(path, root) do
        File.unlink(path)
        target = File.join(root, "linked.json")
        File.write(target, "{}")
        File.chmod(0o600, target)
        File.symlink(target, path)
      end,
      non_private: ->(path, _root) { File.chmod(0o644, path) }
    }

    invalidators.each do |kind, invalidate|
      Dir.mktmpdir("activeimpact-invalid-", @state_root) do |temp_root|
        session_id = "invalid-#{kind}"
        invoke(event(session_id: session_id), temp_root: temp_root)
        invalidate.call(state_files(temp_root).fetch(0), temp_root)
        result = invoke(event(source: "resume", session_id: session_id), temp_root: temp_root)

        expect(result.last.fetch("systemMessage")).to include("corrupt")
      end
    end
  end

  it "falls back cleanly when Git is unavailable" do
    allow(Open3).to receive(:capture3).and_raise(Errno::ENOENT)

    status, output = invoke(event)

    expect(status).to eq(0)
    expect(output.fetch("systemMessage")).to include("session context is unavailable")
    expect(state_files).to be_empty
  end

  it "isolates equal session identifiers across different project roots" do
    Dir.mktmpdir("activeimpact-other-") do |other_root|
      git_at(other_root, "init", "--quiet", "-b", "main")
      git_at(other_root, "config", "user.name", "Offline test")
      git_at(other_root, "config", "user.email", "offline@example.test")
      git_at(other_root, "commit", "--quiet", "--allow-empty", "-m", "Fixture")

      invoke(event(session_id: "same-session"))
      invoke(event(session_id: "same-session", root: other_root))
    end

    expect(state_files.size).to eq(2)
    expect(state_files.map { |path| File.dirname(path, 2) }.uniq.size).to eq(2)
  end

  it "keeps concurrent sessions in distinct state files" do
    results = %w[first second].map do |session_id|
      Thread.new { invoke(event(session_id: session_id)) }
    end.map(&:value)

    expect(results).to all(eq([0, nil]))
    expect(state_files.size).to eq(2)
  end

  def git_at(root, *args)
    _output, error, status = Open3.capture3("git", *args, chdir: root)
    raise error unless status.success?
  end

  def set_pending_turn(state)
    digest = Digest::SHA256.hexdigest("saved-turn")
    state["active_turn_digest"] = digest
    state["pending_turn_digest"] = digest
  end
end
