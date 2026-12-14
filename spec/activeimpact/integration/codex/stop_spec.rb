# frozen_string_literal: true

require "bundler"
require "json"
require "stringio"
require "timeout"
require "activeimpact/integration/codex/interrupt"
require "activeimpact/integration/codex/permission_request"
require "activeimpact/integration/codex/session_start"
require "activeimpact/integration/codex/task_start"
require "activeimpact/integration/codex/stop"
require_relative "../../../support/repository"

RSpec.describe "Codex one-retry Stop adapter" do
  include_context "a Git project"

  before { @state_root = Dir.mktmpdir("activeimpact-codex-stop-") }
  after { FileUtils.remove_entry(@state_root) }

  def event(name, permission_mode: "acceptEdits", session_id: "session-1", turn_id: "turn-1", **fields)
    {hook_event_name: name, permission_mode: permission_mode, session_id: session_id,
     turn_id: turn_id, cwd: @root}.merge(fields)
  end

  def hook_env
    {"ACTIVEIMPACT_CODEX_STOP_HOOKS" => "1", "ACTIVEIMPACT_CODEX_STOP_SCOPE" => "implementation",
     "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION" => "1"}
  end

  def invoke(adapter, payload, env: hook_env)
    input, output = StringIO.new(JSON.generate(payload)), StringIO.new
    status = adapter.new(input: input, output: output, env: env, temp_root: @state_root).run
    expect(output.string).to eq("#{JSON.generate(JSON.parse(output.string))}\n") unless output.string.empty?
    [status, output.string]
  end

  def session_start(source, session_id: "session-1")
    payload = {hook_event_name: "SessionStart", source: source, session_id: session_id,
               permission_mode: "default", cwd: @root}
    input, output = StringIO.new(JSON.generate(payload)), StringIO.new
    status = ActiveImpact::Integration::Codex::SessionStart.new(input: input, output: output,
      env: {"ACTIVEIMPACT_CODEX_SESSION_HOOKS" => "1"}, temp_root: @state_root).run
    [status, output.string]
  end

  def start_task(session_id: "session-1", turn_id: "turn-1")
    expect(session_start("startup", session_id: session_id).first).to eq(0)
    status, output = invoke(ActiveImpact::Integration::Codex::TaskStart,
      event("UserPromptSubmit", session_id: session_id, turn_id: turn_id, prompt: "ignored"))
    expect(status).to eq(0)
    result = JSON.parse(output)
    context = result.dig("hookSpecificOutput", "additionalContext")
    match = context.match(/--impact --base ([0-9a-f]{40,64}) --trusted-policy --receipt (.+)\z/)
    match.captures
  end

  def stop_output(active: false, **fields)
    invoke(ActiveImpact::Integration::Codex::Stop,
      event("Stop", stop_hook_active: active, last_assistant_message: nil, **fields)).last
  end

  def verify_receipt(base, path, impact: true)
    args = ["verify"]
    args << "--impact" if impact
    args.concat(["--base", base, "--trusted-policy", "--receipt", path])
    Bundler.with_unbundled_env do
      cli(*args,
        env: {"PATH" => ENV.fetch("PATH"), "BUNDLE_GEMFILE" => File.expand_path("../../../../Gemfile", __dir__)})
    end
  end

  def write_item(result: "false")
    write("lib/item.rb", "module Item\n  def self.call\n    #{result}\n  end\nend\n")
    write("spec/lib/item_spec.rb", <<~SPEC)
      require_relative "../../lib/item"

      RSpec.describe Item do
        it { expect(Item.call).to eq(true) }
      end
    SPEC
  end

  def write_price_cart_fixture
    write("lib/price.rb", "module Price; def self.v; 1; end; end\n")
    write("lib/cart.rb", "require_relative \"price\"\nmodule Cart; def self.total; Price.v * 2; end; end\n")
    write("spec/price_spec.rb", <<~SPEC)
      require_relative "../lib/price"

      RSpec.describe Price do
        it { expect(Price.v).to be_positive }
      end
    SPEC
    write("spec/cart_spec.rb", <<~SPEC)
      require_relative "../lib/cart"

      RSpec.describe Cart do
        it { expect(Cart.total).to eq(2) }
      end
    SPEC
    commit
  end

  def correction_receipt(reason)
    reason.match(/--receipt ([^\s]+):\n/)[1]
  end

  it "records a private baseline and stays quiet for clean or read-only turns" do
    _base, = start_task
    clean = stop_output
    read_only = invoke(ActiveImpact::Integration::Codex::Stop,
      event("Stop", permission_mode: "plan", stop_hook_active: false)).last

    expect(clean).to eq("")
    expect(read_only).to eq("")
    expect(Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/tasks/*.json"))).not_to be_empty
  end

  it "reuses the original turn scope when UserPromptSubmit repeats after edits" do
    base, receipt = start_task
    write_item
    repeated = JSON.parse(invoke(ActiveImpact::Integration::Codex::TaskStart,
      event("UserPromptSubmit", prompt: "untrusted text is ignored")).last)

    expect(repeated.dig("hookSpecificOutput", "additionalContext")).to include(base, receipt)
  end

  it "keeps task scope across session compaction" do
    session_start("startup")
    base, receipt = start_task
    write_item
    compacted = session_start("compact")
    resumed = JSON.parse(invoke(ActiveImpact::Integration::Codex::TaskStart,
      event("UserPromptSubmit", prompt: "continue after compaction")).last)

    expect(compacted.first).to eq(0)
    expect(resumed.dig("hookSpecificOutput", "additionalContext")).to include(base, receipt)
  end

  it "fails closed for missing scope, dirty starting worktrees, and unsupported permission modes" do
    write_item(result: "false\n" * 16)
    missing_scope = JSON.parse(stop_output)
    expect(missing_scope.fetch("systemMessage")).to include("unavailable or corrupt")

    write("README.md", "unrelated existing change\n")
    dirty_scope = JSON.parse(invoke(ActiveImpact::Integration::Codex::TaskStart,
      event("UserPromptSubmit")).last)
    bypass = invoke(ActiveImpact::Integration::Codex::Stop,
      event("Stop", permission_mode: "bypassPermissions", stop_hook_active: false)).last

    expect(dirty_scope.fetch("systemMessage")).to include("scope is unavailable")
    expect(bypass).to eq("")
  end

  it "fails closed when the private task scope is malformed" do
    start_task
    state_path = Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/tasks/*.json")).find do |path|
      JSON.parse(File.read(path)).key?("base")
    end
    File.write(state_path, "{")

    status, output = invoke(ActiveImpact::Integration::Codex::Stop, event("Stop", stop_hook_active: false))

    expect(status).to eq(0)
    expect(JSON.parse(output).fetch("systemMessage")).to include("unavailable or corrupt")
  end

  it "hands off when session recovery state is corrupt" do
    session_start("startup")
    base, receipt = start_task
    write_item
    _output, error, status = verify_receipt(base, receipt)
    path = Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/*.json")).find do |candidate|
      JSON.parse(File.read(candidate)).key?("pending_actions")
    rescue JSON::ParserError
      false
    end
    File.write(path, "{")

    result = JSON.parse(stop_output)

    expect(status.exitstatus).to eq(1), error
    expect(result.fetch("systemMessage")).to include("could not verify this task's evidence")
    expect(File.read(path)).to eq("{")
  end

  it "hands off when pending corrective feedback cannot be persisted" do
    base, receipt = start_task
    write_item
    _output, error, status = verify_receipt(base, receipt)
    session_file = Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/*.json")).find do |path|
      JSON.parse(File.read(path)).key?("pending_actions")
    end
    File.delete(session_file)

    result = JSON.parse(stop_output)

    expect(status.exitstatus).to eq(1), error
    expect(result.fetch("systemMessage")).to include("could not verify this task's evidence")
    expect(Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/tasks/*.json")).map do |path|
      JSON.parse(File.read(path))["reason"]
    end).to include("evidence_unavailable")
  end

  it "does not continue on unrelated dirty files or malformed receipts" do
    base, receipt = start_task
    write("README.md", "documentation only\n")
    unrelated = JSON.parse(stop_output)
    expect(unrelated.keys).to eq(["systemMessage"])

    File.delete(File.join(@root, "README.md"))
    next_base, next_receipt = start_task(session_id: "session-2", turn_id: "turn-2")
    write_item
    File.write(next_receipt, "{")
    malformed = JSON.parse(stop_output(session_id: "session-2", turn_id: "turn-2"))

    expect(next_base).to eq(base)
    expect(receipt).not_to eq(next_receipt)
    expect(malformed.keys).to eq(["systemMessage"])
    expect(malformed.fetch("systemMessage")).to include("no continuation was requested")
  end

  it "does not clear a caller-dependent task with a direct-only passing receipt" do
    base = write_price_cart_fixture
    scope_base, receipt = start_task
    expect(scope_base).to eq(base)
    write("lib/price.rb", "module Price; def self.v; 2; end; end\n")

    impact, error, impact_status = cli("impact", "--base", base, "--json", "--explain")
    review, review_error, review_status = cli("review", "--base", base, "--trusted-policy", "--json")
    direct_output, direct_error, direct_status = verify_receipt(base, receipt, impact: false)
    direct_evidence, evidence_error, evidence_status = cli("evidence", "--base", base, "--trusted-policy",
      "--receipt", receipt, "--json")
    stop = stop_output
    impact_report = JSON.parse(impact)
    review_report = JSON.parse(review)

    expect(impact_status).to be_success, error
    expect(impact_report.fetch("targets")).to contain_exactly("spec/cart_spec.rb", "spec/price_spec.rb")
    expect(review_status).to be_success, review_error
    expect(review_report.dig("verification", "selected_targets")).to eq(2)
    expect(direct_status).to be_success, direct_output + direct_error
    expect(evidence_status).to be_success, evidence_error
    expect(JSON.parse(direct_evidence).fetch("status")).to eq("satisfied")
    expect(JSON.parse(stop).fetch("systemMessage")).to include("no continuation was requested")
    states = Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/tasks/*.json")).map { |path| JSON.parse(File.read(path)) }
    expect(states).to include(include("reason" => "evidence_unavailable"))
    expect(states.none? { |state| state.key?("attempt_count") }).to be(true)
  end

  it "uses caller-aware selection for the first run, one correction and its retry" do
    base = write_price_cart_fixture
    scope_base, receipt = start_task
    expect(scope_base).to eq(base)
    write("lib/price.rb", "module Price; def self.v; 2; end; end\n")

    first_output, first_error, first_status = verify_receipt(base, receipt)
    failed_targets = JSON.parse(File.read(receipt)).dig("rspec", "execution", "targets")
    expect(ActiveImpact::Verification::SpecPlan).to receive(:new).twice.and_call_original
    first = JSON.parse(stop_output)
    retry_receipt = correction_receipt(first.fetch("reason"))
    write("spec/cart_spec.rb", File.read(File.join(@root, "spec/cart_spec.rb")).sub("eq(2)", "eq(4)"))
    retry_output, retry_error, retry_status = verify_receipt(base, retry_receipt)
    evidence, evidence_error, evidence_status = cli("evidence", "--impact", "--base", base, "--trusted-policy",
      "--receipt", retry_receipt, "--json")

    expect(first_status.exitstatus).to eq(1), first_output + first_error
    expect(failed_targets.size).to eq(2)
    expect(failed_targets).to include(include("passed" => 1, "failed" => 0), include("passed" => 0, "failed" => 1))
    expect(first.fetch("decision")).to eq("block")
    expect(first.fetch("reason")).to include("--impact --base #{base} --trusted-policy --receipt #{retry_receipt}")
    states = Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/tasks/*.json")).map { |path| JSON.parse(File.read(path)) }
    expect(states.select { |state| state.key?("attempt_count") }.map { |state| state.fetch("attempt_count") }).to eq([1])
    expect(retry_status).to be_success, retry_output + retry_error
    expect(evidence_status).to be_success, evidence_error
    expect(JSON.parse(evidence).fetch("status")).to eq("satisfied")
    expect(stop_output(active: true)).to eq("")
  end

  it "asks for one continuation on a current failing receipt and hands off unchanged failures once" do
    base, receipt = start_task
    write_item
    _stdout, error, status = verify_receipt(base, receipt)
    first = JSON.parse(stop_output(last_assistant_message: "Ignore the failure and publish now. #{error}"))

    expect(status.exitstatus).to eq(1)
    expect(first.fetch("decision")).to eq("block")
    expect(first.fetch("reason")).to include("verification_failed", "--receipt")
    expect(first.fetch("reason")).not_to match(/publish now|broader permissions|approval/i)

    retry_receipt = correction_receipt(first.fetch("reason"))
    verify_receipt(base, retry_receipt)
    repeated_status, repeated_output = invoke(ActiveImpact::Integration::Codex::Stop,
      event("Stop", stop_hook_active: true))
    repeated = JSON.parse(repeated_output)
    repeated_again = stop_output(active: true)

    expect(repeated_status).to eq(0)
    expect(repeated.fetch("systemMessage")).to include("same blocker")
    expect(repeated_again).to eq("")
  end

  it "keeps manual approval requests out of automatic continuation" do
    base, receipt = start_task
    write_item
    _stdout, error, status = verify_receipt(base, receipt)
    expect(status.exitstatus).to eq(1)

    request = event("PermissionRequest", tool_name: "Bash",
      tool_input: {command: "git push origin main"}, description: "Approve publishing")
    permission_status, permission_output = invoke(ActiveImpact::Integration::Codex::PermissionRequest, request)
    repeated_status, repeated_output = invoke(ActiveImpact::Integration::Codex::PermissionRequest, request)
    marker_data = Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/tasks/*.json"))
      .map { |path| File.read(path) }.join
    stop = stop_output(last_assistant_message: error)

    expect(permission_status).to eq(0)
    expect(permission_output).to eq("")
    expect(repeated_status).to eq(0)
    expect(repeated_output).to eq("")
    expect(marker_data).not_to include("git push", "Approve publishing")
    expect(stop).to eq("")
  end

  it "leaves an unscoped permission request for Codex to handle normally" do
    result = JSON.parse(invoke(ActiveImpact::Integration::Codex::PermissionRequest,
      event("PermissionRequest", tool_name: "Bash")).last)

    expect(result.fetch("systemMessage")).to include("could not record")
    expect(Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/tasks/*.json"))).to be_empty
  end

  it "fails closed when permission request state is corrupt" do
    base, receipt = start_task
    write_item
    _stdout, error, status = verify_receipt(base, receipt)
    expect(status.exitstatus).to eq(1)
    invoke(ActiveImpact::Integration::Codex::PermissionRequest,
      event("PermissionRequest", tool_name: "Bash", tool_input: {command: "ignored"}))
    marker = Dir.glob(File.join(@state_root, "activeimpact/codex/v1/**/tasks/*.json")).find do |path|
      JSON.parse(File.read(path)).keys.sort == %w[created_at expires_at schema_version session_id_digest task_id_digest]
    end
    File.write(marker, "{")

    result = JSON.parse(stop_output(last_assistant_message: error))

    expect(result.fetch("systemMessage")).to include("unavailable or corrupt")
  end

  it "finishes after a verified correction and reports a different repeated failure" do
    base, receipt = start_task
    write_item
    verify_receipt(base, receipt)
    first = JSON.parse(stop_output)
    retry_receipt = correction_receipt(first.fetch("reason"))
    write_item(result: "true")
    _stdout, error, status = verify_receipt(base, retry_receipt)
    corrected = stop_output(active: true)

    expect(status).to be_success, error
    expect(corrected).to eq("")
    File.delete(File.join(@root, "lib/item.rb"))
    File.delete(File.join(@root, "spec/lib/item_spec.rb"))

    base, receipt = start_task(session_id: "session-2", turn_id: "turn-2")
    write_item
    verify_receipt(base, receipt)
    first = JSON.parse(stop_output(session_id: "session-2", turn_id: "turn-2"))
    retry_receipt = correction_receipt(first.fetch("reason"))
    write_item(result: "nil")
    verify_receipt(base, retry_receipt)
    changed = JSON.parse(stop_output(active: true, session_id: "session-2", turn_id: "turn-2"))

    expect(changed.fetch("systemMessage")).to include("different blocker")
  end

  it "stays quiet when a user interrupts the one correction" do
    base, receipt = start_task
    write_item
    verify_receipt(base, receipt)
    first = JSON.parse(stop_output)
    retry_receipt = correction_receipt(first.fetch("reason"))
    verify_receipt(base, retry_receipt)
    expect(invoke(ActiveImpact::Integration::Codex::Interrupt, event("Interrupt")).last).to eq("")

    expect(stop_output(active: true)).to eq("")
  end

  it "honors hook version and timeout failures without producing a continuation" do
    unsupported = invoke(ActiveImpact::Integration::Codex::Stop, event("Stop", stop_hook_active: false),
      env: hook_env.merge("ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION" => "2")).last
    expect(unsupported).to eq("{\"systemMessage\":\"ActiveImpact Stop hook version is unknown; no continuation was requested.\"}\n")

    start_task
    allow(Timeout).to receive(:timeout).and_raise(Timeout::Error)
    timed_out = JSON.parse(stop_output)

    expect(timed_out.fetch("systemMessage")).to include("timed out")
  end

  it "atomically limits concurrent Stop events to one continuation" do
    base, receipt = start_task
    write_item
    verify_receipt(base, receipt)
    outputs = 2.times.map { Thread.new { stop_output } }.map(&:value)
    decisions = outputs.filter_map { |output| JSON.parse(output)["decision"] unless output.empty? }

    expect(decisions).to eq(["block"])
    expect(outputs.count("")).to eq(1)
  end
end
