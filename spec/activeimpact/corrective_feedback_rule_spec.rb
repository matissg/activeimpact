# frozen_string_literal: true

require "activeimpact/presentation/corrective_feedback"
require "activeimpact/integration/codex/session_state_rules"

module ActiveImpact
  module Integration
    module Codex
      RSpec.describe "corrective feedback rules" do
        it "keeps finite Ruby rules symbol keyed and maps wire values by allowlist" do
          expect(CorrectiveFeedbackRule::ACTIONS.keys).to all(be_a(Symbol))
          expect(CorrectiveFeedbackRule::NEXT_CHECKS.keys).to all(be_a(Symbol))
          expect(CorrectiveFeedbackRule::SEVERITIES).to eq(%i[error advisory info])
          expect(CorrectiveFeedbackRule::ACTION_CODES.fetch("missing_verification")).to eq(:missing_verification)
          expect(CorrectiveFeedbackRule::ACTION_CODES["unknown-reason"]).to be_nil
          expect(CorrectiveFeedbackRule::FINDING_CODES).not_to include(:missing_verification)
        end

        it "validates persisted string identifiers without symbolizing unknown values" do
          digest = "a" * 16
          action = {"id" => "ai-missing_verification-#{digest}", "reason" => "missing_verification",
                    "decision" => "block", "severity" => "error", "location" => nil,
                    "instruction" => CorrectiveFeedbackRule::ACTIONS.fetch(:missing_verification),
                    "next_check" => "run_full_suite", "evidence_reference" => nil}

          expect(SessionStateRules.valid_action?(action)).to be(true)
          expect(SessionStateRules.valid_action?(action.merge("reason" => "unknown-reason"))).to be_falsey
        end
      end
    end
  end
end
