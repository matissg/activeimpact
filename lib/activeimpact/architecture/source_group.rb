# frozen_string_literal: true

module ActiveImpact
  module Architecture
    class SourceGroup
      GROUPING_ID = "activeimpact-source-groups-v2"
      TEMPLATE_EXTENSIONS = %w[.erb .haml .slim].freeze

      def self.for(path, layout: nil)
        owner = layout&.owner(path) || "."
        local = layout ? layout.local_path(path) : path
        group = case local
        when %r{\Aapp/interactions/([^/]+)/} then "app/interactions/#{$1}"
        when %r{\Aapp/([^/]+)/} then "app/#{$1}"
        else local.split("/").first
        end
        (owner == ".") ? group : "#{owner}/#{group}"
      end

      def self.parents(group, layout: nil)
        owner = layout&.roots&.find { |root| root != "." && group.start_with?("#{root}/") }
        if owner
          local = group.delete_prefix("#{owner}/")
          return [owner, "#{owner}/app"] if local.start_with?("app/")
          return [owner]
        end
        return ["app", "app/interactions"] if group.start_with?("app/interactions/")
        return ["app", "app/interactions"] if group == "app/interactions"
        return ["app"] if group.start_with?("app/")

        []
      end

      def self.template?(path)
        TEMPLATE_EXTENSIONS.include?(File.extname(path))
      end

      def self.ruby?(path, layout: nil)
        local = layout ? layout.local_path(path) : path
        %w[.rb .rake].include?(File.extname(local)) ||
          (local.start_with?("bin/", "exe/") && File.extname(local).empty?)
      end

      def self.test?(path, layout: nil)
        local = layout ? layout.local_path(path) : path
        local.start_with?("spec/", "test/")
      end
    end
  end
end
