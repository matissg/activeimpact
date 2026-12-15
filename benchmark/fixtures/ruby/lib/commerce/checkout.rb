# frozen_string_literal: true

require_relative "total"

module Commerce
  class Checkout
    def self.call
      Total.call(10)
    end
  end
end
