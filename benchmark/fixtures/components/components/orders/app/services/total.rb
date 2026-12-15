# frozen_string_literal: true

require_relative "../models/price_snapshot"

class Total
  def self.value
    2 * PriceSnapshot.value
  end
end
