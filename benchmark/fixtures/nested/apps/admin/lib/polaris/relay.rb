# frozen_string_literal: true

require_relative "signal"

module Polaris
  class Relay
    def self.status
      Signal.status
    end
  end
end
