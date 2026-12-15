# frozen_string_literal: true

require_relative "../../../../app/models/price"

class PriceSnapshot
  def self.value
    Price.value
  end
end
