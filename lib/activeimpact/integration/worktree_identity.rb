# frozen_string_literal: true

require_relative "../verification"

module ActiveImpact
  module Integration
    module WorktreeIdentity
      def self.for(changes)
        Verification::WorktreeFingerprint.new(changes, targets: [], options: {}, policy: nil)
      end
    end

    private_constant :WorktreeIdentity
  end
end
