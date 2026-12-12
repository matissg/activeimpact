# frozen_string_literal: true

module ActiveImpact
  class Audit
    Diagnostic = Data.define(:path, :line, :kind, :message) do
      def to_s
        location = [path, line].compact.join(":")
        [location, message].reject(&:empty?).join(": ")
      end
    end
  end
end
