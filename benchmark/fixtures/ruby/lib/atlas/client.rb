# frozen_string_literal: true

require_relative "beacon"

module Atlas
  class Client
    def self.status
      Beacon.status
    end
  end
end
