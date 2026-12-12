# frozen_string_literal: true

require_relative "routes"

module ActiveImpact
  class Audit
    class RailsCalls
      include Routes

      def initialize(path, references, warnings)
        @path = path
        @references = references
        @warnings = warnings
        @scope = ""
        @routing = path == "config/routes.rb" || path.start_with?("config/routes/")
      end

      def record(node, &block)
        record_lookup(node)
        if @routing && !node.receiver
          with_routes(node, &block)
        else
          yield
        end
      end

      private

      def literal(node)
        node.unescaped if node.is_a?(Prism::StringNode) || node.is_a?(Prism::SymbolNode)
      end

      def option(node, name)
        options = node.arguments&.arguments&.last
        return unless options.is_a?(Prism::KeywordHashNode)
        pair = options.elements.grep(Prism::AssocNode).find { |item| literal(item.key) == name }
        pair&.value
      end

      def keyword(node, name)
        literal(option(node, name))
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
        when :send, :public_send, :__send__
          warn_dynamic(node) unless literal(node.arguments&.arguments&.first)
        end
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
