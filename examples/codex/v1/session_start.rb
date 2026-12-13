# frozen_string_literal: true

require "json"

exit 0 unless ENV["ACTIVEIMPACT_CODEX_SESSION_HOOKS"] == "1"

begin
  require "activeimpact/integrations/codex/session_start"
rescue LoadError
  puts JSON.generate(systemMessage: "ActiveImpact is unavailable; session context was not loaded.")
  exit 0
end

ActiveImpact::Integrations::Codex::SessionStart.new.run
