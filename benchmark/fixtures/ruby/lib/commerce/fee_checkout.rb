# frozen_string_literal: true

require_relative "../legacy/fee" if File.file?(File.expand_path("../legacy/fee.rb", __dir__))

module Commerce
  class FeeCheckout
    def self.call
      Legacy::Fee.call
    end
  end
end
