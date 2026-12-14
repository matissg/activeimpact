# frozen_string_literal: true

require "json"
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
      "examples/codex/v1/activeimpact_session_start_v1.rb", "examples/codex/v1/activeimpact_task_start_v1.rb",
      "examples/codex/v1/activeimpact_permission_request_v1.rb", "examples/codex/v1/activeimpact_stop_v1.rb",
      "examples/codex/v1/activeimpact_interrupt_v1.rb")
    expect(installation.files).not_to include("examples/codex/v1/session_start.rb", "examples/codex/v1/task_start.rb",
      "examples/codex/v1/permission_request.rb", "examples/codex/v1/stop.rb", "examples/codex/v1/interrupt.rb")
  end

  it "runs the installed README and hook lifecycle without loading from the checkout" do
    expect(consumer.gem_loaded_path).to eq(installation.gem_root)
    expect(consumer.gem_loaded_path).not_to start_with("#{source_root}/")

    run_session_start
    contexts = %w[correction permission cancellation].to_h { |turn| [turn, consumer.task_context("session", turn)] }
    expect(contexts.values.map(&:first).uniq).to eq([consumer.git_head])
    expect(Dir.glob(File.join(consumer.state_root, "activeimpact/codex/v1/**/*.json"))).not_to be_empty

    fail_price_verifications(contexts)
    correction = blocking_stop("correction", contexts)
    suppress_permission_stop(contexts)
    cancel_stop(contexts)
    finish_correction(correction, contexts.fetch("correction"))
    expect(consumer.gem_specs.filter_map { |state| state["attempt_count"] }.sort).to eq([1, 1])
  end

  it "uses fixed fallbacks when the installed hook commands cannot load gems" do
    fallbacks = MissingGemCodexHooks.new(installation, packaged_hooks).run
    expect_missing_gem_fallbacks(fallbacks)
  end

  def run_session_start
    expect_quiet_hook("SessionStart", nil, source: "startup")
  end

  def fail_price_verifications(contexts)
    File.write(File.join(consumer.project, "lib/price.rb"), "module Price; def self.v; 2; end; end\n")
    contexts.each_value do |base, receipt|
      _output, error, status = consumer.verify(base, receipt)
      expect(status.exitstatus).to eq(1), error
    end
  end

  def blocking_stop(turn, contexts)
    output, error, status = consumer.hook("Stop", "session", turn, stop_hook_active: false)
    result = JSON.parse(output)
    expect(status.exitstatus).to eq(0), error
    expect(error).to eq("")
    expect(result.fetch("decision")).to eq("block")
    expect(result.fetch("reason")).to include("--impact --base #{contexts.fetch(turn).first} --trusted-policy")
    result
  end

  def suppress_permission_stop(contexts)
    _base, receipt = contexts.fetch("permission")
    expect_quiet_hook("PermissionRequest", "permission", tool_name: "Bash", tool_input: {command: "ignored"})
    _output, error, status = consumer.verify(contexts.fetch("permission").first, receipt)
    expect(status.exitstatus).to eq(1), error
    expect_quiet_hook("Stop", "permission", stop_hook_active: false)
  end

  def cancel_stop(contexts)
    blocking_stop("cancellation", contexts)
    expect_quiet_hook("Interrupt", "cancellation")
    expect_quiet_hook("Stop", "cancellation", stop_hook_active: true)
  end

  def finish_correction(decision, context)
    receipt = consumer.receipt_from(decision.fetch("reason"))
    File.write(File.join(consumer.project, "lib/cart.rb"),
      "require_relative \"price\"\nmodule Cart; def self.total; Price.v; end; end\n")
    _output, error, status = consumer.verify(context.first, receipt)
    expect(status).to be_success, error
    expect_quiet_hook("Stop", "correction", stop_hook_active: true)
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

  def expect_quiet_hook(event, turn, **fields)
    output, error, status = consumer.hook(event, "session", turn, **fields)
    expect([status.exitstatus, error, output]).to eq([0, "", ""])
  end

  def packaged_hooks
    path = File.join(installation.gem_root, "examples/codex/v1/hooks.json")
    JSON.parse(File.read(path))
  end
end
