# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"
require "activeimpact/integration/codex/interrupt"
require "activeimpact/integration/codex/permission_request"
require "activeimpact/integration/codex/session_start"
require "activeimpact/integration/codex/stop"
require "activeimpact/integration/codex/task_start"
require_relative "../../../support/repository"

module ActiveImpact
  module Integration
    module Codex
      RSpec.describe "turn hook races" do
        include_context "a Git project"

        before { @state_root = Dir.mktmpdir("activeimpact-turn-race-") }
        after { FileUtils.remove_entry(@state_root) }

        it "keeps an approval or cancellation received during assessment ahead of Stop" do
          [PermissionRequest, Interrupt].each_with_index do |adapter, index|
            session_id = "race-session-#{index}"
            start_task(session_id)
            entered, release = Queue.new, Queue.new
            assessment = double(call: blocker_outcome)
            allow(StopAssessment).to receive(:new).and_return(assessment)
            allow(assessment).to receive(:call) do
              entered << true
              release.pop
              blocker_outcome
            end

            stop = Thread.new { invoke(Stop, event("Stop", session_id, stop_hook_active: false)) }
            entered.pop
            marker_event = (adapter == PermissionRequest) ? "PermissionRequest" : "Interrupt"
            request = event(marker_event, session_id, tool_name: "Bash")
            expect(invoke(adapter, request).last).to eq("")
            release << true

            expect(stop.value.last).to eq("")
          end
        end

        def start_task(session_id)
          session_event = {hook_event_name: "SessionStart", source: "startup", permission_mode: "default",
                           session_id: session_id, cwd: @root}
          expect(invoke(SessionStart, session_event,
            "ACTIVEIMPACT_CODEX_SESSION_HOOKS" => "1").last).to eq("")
          expect(invoke(TaskStart, event("UserPromptSubmit", session_id)).last).not_to eq("")
        end

        def invoke(adapter, payload, env = hook_env)
          input, output = StringIO.new(JSON.generate(payload)), StringIO.new
          adapter.new(input: input, output: output, env: env, temp_root: @state_root).run
          [0, output.string]
        end

        def event(name, session_id, **fields)
          {hook_event_name: name, permission_mode: "acceptEdits", session_id: session_id,
           turn_id: "turn-#{session_id}", cwd: @root}.merge(fields)
        end

        def hook_env
          {"ACTIVEIMPACT_CODEX_STOP_HOOKS" => "1", "ACTIVEIMPACT_CODEX_STOP_SCOPE" => "implementation",
           "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION" => "1"}
        end

        def blocker_outcome
          action = {"decision" => "block", "evidence_reference" => nil, "id" => "ai-size_growth-#{"a" * 16}",
                    "instruction" => CorrectiveFeedbackRule::ACTIONS.fetch(:size_growth), "location" => nil,
                    "next_check" => "rerun_size_check", "reason" => "size_growth", "severity" => "error"}
          data = Data.define(:status, :finding_fingerprint, :feedback)
          data.new(:blocker, "a" * 64, {"decision" => "block", "actions" => [action]})
        end
      end
    end
  end
end
