# frozen_string_literal: true

require "json"

module ActiveImpact
  module Integration
    module Codex
      module HookInput
        MAX_BYTES = 65_536

        def self.parse(input)
          value = input.read(MAX_BYTES + 1)
          return unless value.is_a?(String) && value.bytesize <= MAX_BYTES
          JSON.parse(value, max_nesting: 12)
        rescue JSON::ParserError, EncodingError
          nil
        end

        def self.identifier?(value)
          value.is_a?(String) && value.valid_encoding? && value.bytesize.between?(1, 256)
        end

        private_constant :MAX_BYTES
      end
      private_constant :HookInput
    end
  end
end
