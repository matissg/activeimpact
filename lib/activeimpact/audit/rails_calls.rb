# frozen_string_literal: true

require_relative "routes"

module ActiveImpact
  class Audit
    class RailsCalls
      include Routes

      def initialize(path, references, warnings, layout: nil)
        @path = path
        @local_path = layout ? layout.local_path(path) : path
        @prefix = if layout && layout.owner(path) != "."
          "#{layout.owner(path)}/"
        else
          ""
        end
        @references = references
        @warnings = warnings
        @scope = ""
        @routing = @local_path == "config/routes.rb" || @local_path.start_with?("config/routes/")
      end

      def record(node)
        record_lookup(node)
        if @routing && !node.receiver
          with_routes(node) { yield }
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
        when :render, :render_to_string
          render(node)
        when :layout
          layout(node, node.arguments&.arguments&.first)
        when :constantize, :safe_constantize
          add(node, :dynamic, literal(node.receiver))
        when :send, :public_send, :__send__
          warn_dynamic(node) unless literal(node.arguments&.arguments&.first)
        end
      end

      def render(node)
        layout(node, option(node, "layout"))
        if option(node, "partial")
          add(node, :partial, keyword(node, "partial"))
        elsif option(node, "template") || option(node, "action")
          add(node, :template, keyword(node, "template") || keyword(node, "action"))
        elsif (target = literal(node.arguments&.arguments&.first))
          kind = @local_path.start_with?("app/controllers/", "app/mailers/") ? :template : :partial
          add(node, kind, target)
        end
      end

      def layout(node, value)
        return unless value.is_a?(Prism::StringNode) && @local_path.start_with?("app/controllers/", "app/mailers/")
        add(node, :layout, "layouts/#{value.unescaped}")
      end

      def add(node, kind, name)
        return warn_dynamic(node) if name.nil? || name.empty?
        @references << Reference.new(kind, name, node.location.start_line, [])
      end

      def warn_dynamic(node)
        @warnings << Diagnostic.new(@path, node.location.start_line, :unresolved_dynamic_reference, "unresolved #{node.name}")
      end
    end
  end
end
