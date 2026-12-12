# frozen_string_literal: true

module ActiveImpact
  class Audit
    class RailsCalls
      def initialize(path, references, warnings)
        @path = path
        @references = references
        @warnings = warnings
        @namespaces = []
        @routing = path == "config/routes.rb" || path.start_with?("config/routes/")
      end

      def record(node)
        if @routing && node.name == :namespace
          @namespaces << literal(node.arguments&.arguments&.first)
          yield
          @namespaces.pop
        else
          route(node) if @routing
          record_lookup(node)
          yield
        end
      end

      private

      def literal(node)
        node.unescaped if node.is_a?(Prism::StringNode) || node.is_a?(Prism::SymbolNode)
      end

      def keyword(node, name)
        options = node.arguments&.arguments&.last
        return unless options.is_a?(Prism::KeywordHashNode)
        pair = options.elements.grep(Prism::AssocNode).find { |item| literal(item.key) == name }
        literal(pair&.value)
      end

      def record_lookup(node)
        case node.name
        when :require_relative, :require
          feature = literal(node.arguments&.arguments&.first)
          add(node, node.name, feature) if feature && !feature.include?("\0")
        when :render
          target = keyword(node, "partial") || keyword(node, "template") || literal(node.arguments&.arguments&.first)
          add(node, :render, target) if target
        when :constantize, :safe_constantize
          add(node, :dynamic, literal(node.receiver))
        when :const_get
          add(node, :dynamic, literal(node.arguments&.arguments&.first))
        when :send, :public_send, :__send__
          warn_dynamic(node) unless literal(node.arguments&.arguments&.first)
        end
      end

      def route(node)
        case node.name
        when :resources, :resource
          names = node.arguments&.arguments.to_a.filter_map { |argument| literal(argument) }
          override = keyword(node, "controller")
          names = [override] if override
          warn_dynamic(node) if names.empty?
          names.each { |name| controller(node, name) }
        when :get, :post, :put, :patch, :delete, :match, :root
          target = keyword(node, "to") || literal(node.arguments&.arguments&.first)
          controller(node, target.split("#").first) if target&.include?("#")
        end
      end

      def controller(node, name)
        path = [*@namespaces, name].compact.join("/")
        add(node, :route, "app/controllers/#{path}_controller.rb")
      end

      def add(node, kind, name)
        return warn_dynamic(node) if name.nil? || name.empty?
        @references << Reference.new(kind, name, node.location.start_line, [])
      end

      def warn_dynamic(node)
        @warnings << "#{@path}:#{node.location.start_line}: unresolved #{node.name}"
      end
    end
  end
end
