# frozen_string_literal: true

require "json"
require "digest"
require "time"
require "open3"
require "rbconfig"
require_relative "../../../support/installed_codex_package"

RSpec.describe "ActiveImpact Codex gem installation" do
  let(:source_root) { File.expand_path("../../../../", __dir__) }
  let(:installation) { @installation ||= IsolatedActiveImpactGem.new(source_root) }
  let(:consumer) { @consumer ||= InstalledCodexConsumer.new(installation) }

  after { @installation&.cleanup }

  it "packages the exact versioned hook filenames referenced by its installed configuration" do
    commands = packaged_hooks.fetch("hooks").values.flat_map do |entries|
      entries.map { |entry| entry.fetch("hooks").first.fetch("command").match(%r{hooks/([^"]+\.rb)}).captures.first }
    end
    expect(commands).to match_array(%w[activeimpact_session_start_v1.rb activeimpact_task_start_v1.rb
      activeimpact_permission_request_v1.rb activeimpact_stop_v1.rb activeimpact_interrupt_v1.rb])
    expect(installation.files).to include("examples/codex/README.md", "examples/codex/v1/hooks.json",
      "examples/codex/v1/activeimpact_codex_bundle_setup_v1.rb",
      "examples/codex/v1/activeimpact_session_start_v1.rb", "examples/codex/v1/activeimpact_task_start_v1.rb",
      "examples/codex/v1/activeimpact_permission_request_v1.rb", "examples/codex/v1/activeimpact_stop_v1.rb",
      "examples/codex/v1/activeimpact_interrupt_v1.rb", "docs/README.md", "docs/getting-started.md",
      "docs/reviewing-testing.md", "docs/agents-ci.md", "docs/architecture-reference.md",
      "docs/contributing.md", "examples/github-actions/activeimpact-trusted-review.yml")
    expect(installation.files.grep(%r{\Abin/agent/})).to be_empty
    expect(installation.files).not_to include("examples/codex/v1/session_start.rb", "examples/codex/v1/task_start.rb",
      "examples/codex/v1/permission_request.rb", "examples/codex/v1/stop.rb", "examples/codex/v1/interrupt.rb")
  end

  it "ships singular command files and matches the installed CLI to the checkout" do
    expect(installation.files).to include(*%w[
      lib/activeimpact/command/audit.rb
      lib/activeimpact/command/changed.rb
      lib/activeimpact/command/inspect.rb
      lib/activeimpact/command/review.rb
      lib/activeimpact/command/review_options.rb
      lib/activeimpact/command/snapshot.rb
    ])
    expect(installation.files.grep(%r{\Alib/activeimpact/commands/})).to be_empty

    %w[version review].each do |command|
      args = (command == "review") ? [command, "--help"] : [command]
      expect(cli_result(installation.gem_root, args)).to eq(cli_result(source_root, args))
    end
  end

  it "runs the installed README and hook lifecycle without loading from the checkout" do
    expect(consumer.gem_loaded_path).to eq(installation.gem_root)
    expect(consumer.gem_loaded_path).not_to start_with("#{source_root}/")

    sessions = %w[correction permission cancellation handoff superseded expiry].to_h do |turn|
      [turn, "#{turn}-session"]
    end
    (sessions.values + ["isolated-session"]).each { |session| run_session_start(session) }
    contexts = sessions.to_h do |turn, session|
      base, receipt = consumer.task_context(session, turn)
      [turn, {session: session, base: base, receipt: receipt}]
    end
    expect(contexts.values.map { |context| context.fetch(:base) }.uniq).to eq([consumer.git_head])
    expect(Dir.glob(File.join(consumer.state_root, "activeimpact/codex/v1/**/*.json"))).not_to be_empty

    fail_price_verifications(contexts)
    correction = blocking_stop("correction", contexts)
    correction_state = session_state("correction-session")
    expect(correction_state.fetch("pending_turn_digest")).to eq(correction_state.fetch("active_turn_digest"))
    expect(correction_state.fetch("pending_actions")).not_to be_empty
    expect_recovery("correction-session", correction_state.fetch("pending_actions"), "resume")
    expect_recovery("correction-session", correction_state.fetch("pending_actions"), "compact")
    expect_recovery("isolated-session", [], "resume")
    suppress_permission_stop(contexts)
    cancel_stop(contexts)
    handoff_action(contexts)
    supersede_action(contexts)
    expire_action(contexts)
    finish_correction(correction, contexts.fetch("correction"))
    corrected = session_state("correction-session")
    expect(corrected).to include("base" => correction_state.fetch("base"),
      "start_identity_digest" => correction_state.fetch("start_identity_digest"),
      "policy_digest" => correction_state.fetch("policy_digest"), "active_turn_digest" => nil,
      "pending_turn_digest" => nil, "pending_actions" => [])
    expect_recovery("correction-session", [], "resume")
    expect_corrupt_recovery("correction-session")
    expect(consumer.gem_specs.filter_map { |state| state["attempt_count"] }.sort).to eq([1, 1, 1, 1, 1, 1])
  end

  it "uses fixed fallbacks when the installed hook commands cannot load gems" do
    fallbacks = MissingGemCodexHooks.new(installation, packaged_hooks).run
    expect_missing_gem_fallbacks(fallbacks)
  end

  it "keeps all packaged hook output clean with quiet and resolving Bundler setups" do
    expect(consumer.gem_loaded_path).to eq(installation.gem_root)
    expect(installation.environment["BUNDLE_GEMFILE"]).to be_nil
    expect_clean_hook_outputs("quiet-bundle")
    quiet_stdout, quiet_stderr, quiet_status = bundler_setup
    expect([quiet_stdout, quiet_stderr, quiet_status.exitstatus]).to eq(["", "", 0])

    write_resolving_gemfile
    expect(install_resolver_lock).to include("Resolving dependencies...")
    expect_clean_hook_outputs("resolving-bundle")
  end

  def run_session_start(session)
    expect_quiet_hook("SessionStart", session, nil, source: "startup")
  end

  def cli_result(root, args)
    executable = (root == source_root) ? File.join(root, "exe/activeimpact") : File.join(installation.gem_home, "bin/activeimpact")
    ruby_options = (root == source_root) ? ["-I#{root}/lib"] : []
    Open3.capture3(installation.environment, RbConfig.ruby, *ruby_options, executable, *args)
      .then { |output, error, status| [output, error, status.exitstatus] }
  end

  def fail_price_verifications(contexts)
    File.write(File.join(consumer.project, "lib/price.rb"), "module Price; def self.v; 2; end; end\n")
    contexts.each_value do |context|
      _output, error, status = consumer.verify(context.fetch(:base), context.fetch(:receipt))
      expect(status.exitstatus).to eq(1), error
    end
  end

  def blocking_stop(turn, contexts)
    context = contexts.fetch(turn)
    results = 2.times.map do
      Thread.new { consumer.hook("Stop", context.fetch(:session), turn, stop_hook_active: false) }
    end.map(&:value)
    expect(results.count { |output, _error, _status| output.empty? }).to eq(1)
    output, error, status = results.find { |result, _error, _status| !result.empty? }
    result = JSON.parse(output)
    expect(status.exitstatus).to eq(0), error
    expect(error).to eq("")
    expect(result.fetch("decision")).to eq("block")
    expect(result.fetch("reason")).to include("--impact --base #{context.fetch(:base)} --trusted-policy")
    result
  end

  def suppress_permission_stop(contexts)
    context = contexts.fetch("permission")
    blocking_stop("permission", contexts)
    expect_quiet_hook("PermissionRequest", context.fetch(:session), "permission",
      tool_name: "Bash", tool_input: {command: "ignored"})
    expect_quiet_hook("Stop", context.fetch(:session), "permission", stop_hook_active: false)
    expect_recovery(context.fetch(:session), [], "resume")
  end

  def cancel_stop(contexts)
    context = contexts.fetch("cancellation")
    blocking_stop("cancellation", contexts)
    expect_quiet_hook("Interrupt", context.fetch(:session), "cancellation")
    expect_quiet_hook("Stop", context.fetch(:session), "cancellation", stop_hook_active: true)
    expect_recovery(context.fetch(:session), [], "resume")
  end

  def handoff_action(contexts)
    context = contexts.fetch("handoff")
    decision = blocking_stop("handoff", contexts)
    _output, error, verify_status = consumer.verify(context.fetch(:base), consumer.receipt_from(decision.fetch("reason")))
    expect(verify_status.exitstatus).to eq(1), error
    output, error, status = consumer.hook("Stop", context.fetch(:session), "handoff", stop_hook_active: true)
    expect(status.exitstatus).to eq(0), error
    expect(JSON.parse(output).fetch("systemMessage")).to include("same blocker")
    expect_recovery(context.fetch(:session), [], "resume")
  end

  def supersede_action(contexts)
    context = contexts.fetch("superseded")
    blocking_stop("superseded", contexts)
    output, error, status = consumer.hook("UserPromptSubmit", context.fetch(:session), "new-turn")
    expect(status.exitstatus).to eq(0), error
    expect(JSON.parse(output).fetch("systemMessage")).to include("scope is unavailable")
    state = session_state(context.fetch(:session))
    expect(state).to include("active_turn_digest" => Digest::SHA256.hexdigest("new-turn"),
      "pending_turn_digest" => nil, "pending_actions" => [])
    expect_recovery(context.fetch(:session), [], "resume")
  end

  def expire_action(contexts)
    context = contexts.fetch("expiry")
    blocking_stop("expiry", contexts)
    path = session_state_path(context.fetch(:session))
    state = JSON.parse(File.read(path))
    expired_at = Time.now.utc - 60
    state["created_at"] = (expired_at - 60).iso8601(6)
    state["expires_at"] = expired_at.iso8601(6)
    File.write(path, JSON.generate(state))
    output, error, status = consumer.hook("SessionStart", context.fetch(:session), source: "resume")
    expect(status.exitstatus).to eq(0), error
    expect(JSON.parse(output).fetch("systemMessage")).to include("missing or expired")
    expect(File).not_to exist(path)
  end

  def finish_correction(decision, context)
    receipt = consumer.receipt_from(decision.fetch("reason"))
    File.write(File.join(consumer.project, "lib/cart.rb"),
      "require_relative \"price\"\nmodule Cart; def self.total; Price.v; end; end\n")
    _output, error, status = consumer.verify(context.fetch(:base), receipt)
    expect(status).to be_success, error
    expect_quiet_hook("Stop", context.fetch(:session), "correction", stop_hook_active: true)
  end

  def session_state(session)
    digest = Digest::SHA256.hexdigest(session)
    consumer.gem_specs.find { |state| state["session_id_digest"] == digest && state.key?("pending_actions") }
  end

  def session_state_path(session)
    digest = Digest::SHA256.hexdigest(session)
    Dir.glob(File.join(consumer.state_root, "activeimpact/codex/v1/**/*.json")).find do |path|
      state = JSON.parse(File.read(path))
      state["session_id_digest"] == digest && state.key?("pending_actions")
    end
  end

  def expect_recovery(session, actions, source)
    output, error, status = consumer.hook("SessionStart", session, source: source)
    expect(status.exitstatus).to eq(0), error
    expect(error).to eq("")
    if actions.empty?
      expect(output).to eq("")
    else
      context = JSON.parse(output).dig("hookSpecificOutput", "additionalContext")
      expect(JSON.parse(context.split("\n", 2).last)).to eq(actions)
    end
  end

  def expect_corrupt_recovery(session)
    path = session_state_path(session)
    saved = JSON.parse(File.read(path)).merge("pending_actions" => nil)
    contents = JSON.generate(saved)
    File.write(path, contents)
    output, error, status = consumer.hook("SessionStart", session, source: "resume")

    expect([status.exitstatus, error, output]).to eq([0, "", "#{JSON.generate(systemMessage: "ActiveImpact session state is unavailable or corrupt; the original baseline was not replaced.")}\n"])
    expect(File.read(path)).to eq(contents)
  end

  def expect_missing_gem_fallbacks(fallbacks)
    expected = {
      "SessionStart" => "ActiveImpact is unavailable; session context was not loaded.",
      "UserPromptSubmit" => "ActiveImpact is unavailable; this implementation turn has no verified scope.",
      "PermissionRequest" => "ActiveImpact is unavailable; this permission request was not recorded.",
      "Stop" => "ActiveImpact is unavailable; no continuation was requested."
    }
    expected.each do |event, message|
      output, error, status = fallbacks.fetch(event)
      expect(status.exitstatus).to eq(0), error
      expect(error).to eq("")
      expect(JSON.parse(output)).to eq("systemMessage" => message)
    end
    output, error, status = fallbacks.fetch("Interrupt")
    expect([status.exitstatus, error, output]).to eq([0, "", ""])
  end

  def expect_quiet_hook(event, session, turn, **fields)
    output, error, status = consumer.hook(event, session, turn, **fields)
    expect([status.exitstatus, error, output]).to eq([0, "", ""])
  end

  def packaged_hooks
    path = File.join(installation.gem_root, "examples/codex/v1/hooks.json")
    JSON.parse(File.read(path))
  end

  def expect_clean_hook_outputs(session)
    outputs = [
      ["SessionStart", consumer.hook("SessionStart", session, source: "startup")],
      ["UserPromptSubmit", consumer.hook("UserPromptSubmit", session, "#{session}-turn")],
      ["PermissionRequest", consumer.hook("PermissionRequest", session, "#{session}-turn", tool_name: "Bash")],
      ["Stop", consumer.hook("Stop", session, "#{session}-turn", stop_hook_active: false)],
      ["Interrupt", consumer.hook("Interrupt", session, "#{session}-turn")]
    ]
    outputs.each { |event, result| expect_hook_output(event, result) }
  end

  def expect_hook_output(event, result)
    stdout, stderr, status = result
    expect(status.exitstatus).to eq(0), stderr
    expect(stderr).to eq("")
    return expect(stdout).to eq("") unless event == "UserPromptSubmit"

    output = JSON.parse(stdout)
    expect(output.dig("hookSpecificOutput", "hookEventName")).to eq(event)
    expect(stdout).to eq("#{JSON.generate(output)}\n")
  end

  def install_resolver_lock
    env = consumer_environment
    stdout, stderr, status = Open3.capture3(env, RbConfig.ruby, "-S", "bundle", "install", "--local",
      chdir: consumer.project)
    expect(status).to be_success, stderr
    expect(stderr).to eq("")
    verify_empty_activeimpact_checksum
    consumer.commit_dependency_lock
    stdout
  end

  def write_resolving_gemfile
    version = Gem::Package.new(installation.artifact).spec.version
    rspec = Gem::Specification.find_by_name("rspec").version
    gemfile = "source \"https://rubygems.org\"\ngem \"activeimpact\", \"=#{version}\", require: false\n" \
      "gem \"rspec\", \"=#{rspec}\"\n"
    File.write(File.join(consumer.project, "Gemfile"), gemfile)
    FileUtils.rm_f(File.join(consumer.project, "Gemfile.lock"))
  end

  def verify_empty_activeimpact_checksum
    version = Gem::Package.new(installation.artifact).spec.version
    lock = File.read(File.join(consumer.project, "Gemfile.lock"))
    checksums = lock.split("CHECKSUMS\n", 2).last.split("\nBUNDLED WITH", 2).first
    activeimpact_entry = /^  activeimpact \(#{Regexp.escape(version.to_s)}\)\n$/
    expect(checksums.lines).to include(match(activeimpact_entry))
  end

  def consumer_environment
    installation.environment.merge("BUNDLE_GEMFILE" => nil, "TMPDIR" => consumer.state_root)
  end

  def bundler_setup
    env = consumer_environment.merge("BUNDLE_GEMFILE" => File.join(consumer.project, "Gemfile"))
    Open3.capture3(env, RbConfig.ruby, "-e", 'require "bundler"; Bundler.setup',
      chdir: consumer.project)
  end
end
