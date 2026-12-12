# frozen_string_literal: true

module ActiveImpact
  module Architecture
    class SourceGroup
      GROUPING_ID = "activeimpact-source-groups-v1"
      TEMPLATE_EXTENSIONS = %w[.erb .haml .slim].freeze

      def self.for(path)
        case path
        when %r{\Aapp/interactions/([^/]+)/} then "app/interactions/#{$1}"
        when %r{\Aapp/([^/]+)/} then "app/#{$1}"
        else path.split("/").first
        end
      end

      def self.parents(group)
        return ["app", "app/interactions"] if group.start_with?("app/interactions/")
        return ["app", "app/interactions"] if group == "app/interactions"
        return ["app"] if group.start_with?("app/")

        []
      end

      def self.template?(path)
        TEMPLATE_EXTENSIONS.include?(File.extname(path))
      end

      def self.ruby?(path)
        %w[.rb .rake].include?(File.extname(path)) ||
          (path.start_with?("bin/", "exe/") && File.extname(path).empty?)
      end

      def self.test?(path)
        path.start_with?("spec/", "test/")
      end
    end
  end
end
