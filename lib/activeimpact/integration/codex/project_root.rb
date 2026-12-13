# frozen_string_literal: true

require "open3"

module ActiveImpact
  module Integration
    module Codex
      module ProjectRoot
        def self.resolve(cwd)
          directory = File.realpath(cwd)
          root, _error, status = Open3.capture3("git", "-C", directory, "rev-parse", "--show-toplevel")
          File.realpath(root.strip) if status.success? && !root.empty?
        end
      end
      private_constant :ProjectRoot
    end
  end
end
