# frozen_string_literal: true

require "json"

exit 0 unless ENV["ACTIVEIMPACT_CODEX_SESSION_HOOKS"] == "1"

begin
  require_relative "activeimpact_codex_bundle_setup_v1"
  require "activeimpact/integration/codex/session_start"
rescue LoadError, Bundler::BundlerError
  puts JSON.generate(systemMessage: "ActiveImpact is unavailable; session context was not loaded.")
  exit 0
end

ActiveImpact::Integration::Codex::SessionStart.new.run
