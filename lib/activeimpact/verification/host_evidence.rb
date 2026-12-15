# frozen_string_literal: true

module ActiveImpact
  class Verification
    HostRequest = Data.define(:base, :head, :inputs_digest, :content_digest, :analyzer_version,
      :required_suite, :eligible_spec_count, :target_digest, :target_count)
    HostEvidence = Data.define(:suite, :status, :complete, :base, :head, :inputs_digest,
      :content_digest, :analyzer_version, :eligible_spec_count)

    class TrustedHostAdapter
      def evidence_for(_request)
        raise NotImplementedError, "Host adapters must provide trusted verification evidence"
      end
    end
  end
end
