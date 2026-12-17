# frozen_string_literal: true

require_relative "cache/ttl"

class Lease
  def self.seconds = Cache::Ttl.seconds
end
