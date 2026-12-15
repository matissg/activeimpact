# frozen_string_literal: true

require "json"

module ActiveImpact
  module Integration
    module Codex
      module HookOutput
        def self.write(output, value)
          return 0 unless value
          output.write(JSON.generate(value))
          output.write("\n")
          output.flush
          0
        end
      end
      private_constant :HookOutput
    end
  end
end
