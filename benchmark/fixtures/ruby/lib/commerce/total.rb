# frozen_string_literal: true

require_relative "tax/rate"

module Commerce
  class Total
    def self.call(base)
      base + (base * Tax::RATE).round
    end
  end
end
