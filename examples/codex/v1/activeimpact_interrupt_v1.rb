# frozen_string_literal: true

require "json"

exit 0 unless ENV["ACTIVEIMPACT_CODEX_STOP_HOOKS"] == "1" && ENV["ACTIVEIMPACT_CODEX_STOP_SCOPE"] == "implementation"

begin
  require_relative "activeimpact_codex_bundle_setup_v1"
  require "activeimpact/integration/codex/interrupt"
rescue LoadError, Bundler::BundlerError
  exit 0
end

ActiveImpact::Integration::Codex::Interrupt.new.run
