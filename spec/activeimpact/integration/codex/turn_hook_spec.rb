# frozen_string_literal: true

require "activeimpact/integration/codex/turn_hook"

module ActiveImpact
  module Integration
    module Codex
      RSpec.describe "shared Codex turn checks" do
        let(:env) do
          {"ACTIVEIMPACT_CODEX_STOP_HOOKS" => "1", "ACTIVEIMPACT_CODEX_STOP_SCOPE" => "implementation",
           "ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION" => "1"}
        end
        let(:payload) do
          {"hook_event_name" => "Stop", "permission_mode" => "acceptEdits", "session_id" => "session",
           "turn_id" => "turn", "cwd" => "/project"}
        end

        it "checks opt-in, scope and hook version from the injected environment" do
          expect([TurnHook.enabled?(env), TurnHook.supported_version?(env)]).to eq([true, true])
          expect(TurnHook.enabled?(env.merge("ACTIVEIMPACT_CODEX_STOP_SCOPE" => "review"))).to be(false)
          expect(TurnHook.supported_version?(env.merge("ACTIVEIMPACT_CODEX_STOP_HOOK_VERSION" => "2"))).to be(false)
        end

        it "checks event identity, implementation permission and scoped payload fields" do
          expect(TurnHook.event?(payload, "Stop")).to be(true)
          expect(TurnHook.implementation_permission?(payload)).to be(true)
          expect(TurnHook.valid_identity?(payload)).to be(true)
          expect(TurnHook.event?(nil, "Stop")).to be(false)
          expect(TurnHook.implementation_permission?(payload.merge("permission_mode" => "plan"))).to be(false)
          expect(TurnHook.valid_identity?(payload.merge("turn_id" => ""))).to be(false)
          expect(TurnHook.valid_identity?(payload.merge("cwd" => "\xFF".b.force_encoding("UTF-8")))).to be(false)
        end
      end
    end
  end
end
