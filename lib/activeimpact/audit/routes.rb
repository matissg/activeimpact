# frozen_string_literal: true

module ActiveImpact
  class Audit
    module Routes
      private

      def with_routes(node)
        previous = @scope
        resource = @resource
        apply_module(node)
        case node.name
        when :resource, :resources then resources(node)
        when :devise_for then devise(node)
        when :get, :post, :put, :patch, :delete, :match, :root then action(node)
        end
        yield
        @resource = resource
        @scope = previous
      end

      def apply_module(node)
        return unless %i[namespace scope resource resources].include?(node.name)
        value = option(node, "module")
        value ||= node.arguments&.arguments&.first if node.name == :namespace
        return if !value || value.is_a?(Prism::NilNode)
        name = literal(value)
        warn_dynamic(node) unless name
        @scope = qualified(name)
      end

      def qualified(name)
        return unless name
        return name.delete_prefix("/") if name.start_with?("/")
        return name if @scope == ""
        "#{@scope}/#{name}" if @scope
      end

      def resources(node)
        override = option(node, "controller")
        names = if override
          [literal(override)].compact
        else
          node.arguments&.arguments.to_a.filter_map { |argument| literal(argument) }
        end
        warn_dynamic(node) if names.empty?
        names.map! { |name| plural(name) } if !override && node.name == :resource
        only = option(node, "only")
        @resource = nil
        if only.is_a?(Prism::ArrayNode) && only.elements.empty?
          @resource = names
        else
          names.each { |name| controller(node, name) }
        end
      end

      def plural(name)
        case name
        when /[^aeiou]y\z/ then name.delete_suffix("y") + "ies"
        when /(?:s|sh|ch|x|z)\z/ then "#{name}es"
        else "#{name}s"
        end
      end

      def action(node)
        to = option(node, "to")
        override = option(node, "controller")
        target = literal(to || node.arguments&.arguments&.first)
        if override
          controller(node, literal(override))
        elsif target&.include?("#")
          controller(node, target.partition("#").first)
        elsif !to && @resource && target
          @resource.each { |name| controller(node, name) }
        elsif !to && target&.match?(%r{\A/?\w+(?:/\w+)+\z})
          controller(node, target.rpartition("/").first)
        end
      end

      def devise(node)
        mappings = option(node, "controllers")
        return unless mappings
        return warn_dynamic(node) unless mappings.is_a?(Prism::HashNode)
        skip = filter_names(option(node, "skip"))
        only = filter_names(option(node, "only"))
        mappings.elements.grep(Prism::AssocNode).each do |pair|
          key = literal(pair.key)
          next if skip.include?(key) || (only.any? && !only.include?(key))
          controller(node, literal(pair.value))
        end
      end

      def filter_names(value)
        nodes = value.is_a?(Prism::ArrayNode) ? value.elements : [value]
        nodes.filter_map { |node| literal(node) }
      end

      def controller(node, name)
        return warn_dynamic(node) if !name || name.empty?
        path = qualified(name)
        add(node, :route, "#{@prefix}app/controllers/#{path}_controller.rb") if path
      end
    end
  end
end
