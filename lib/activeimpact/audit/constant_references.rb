# frozen_string_literal: true

module ActiveImpact
  class Audit
    module ConstantReferences
      def visit_constant_write_node(node)
        @assignments << [*@nesting.last, node.name].join("::")
        super
      end

      def visit_constant_path_write_node(node)
        name = constant_name(node.target)
        if name
          @assignments << (name.start_with?("::") ? name.delete_prefix("::") : [*@nesting.last, name].join("::"))
        end
        visit(node.target.parent)
        visit(node.value)
      end

      def visit_constant_read_node(node)
        reference(node, :constant)
      end

      def visit_constant_path_node(node)
        reference(node, :constant)
      end

      private

      def constant?(node)
        node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)
      end

      def constant_name(node)
        return node.name.to_s if node.is_a?(Prism::ConstantReadNode)
        node.full_name if node.is_a?(Prism::ConstantPathNode)
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        nil
      end

      def example_group?(node)
        %i[describe context].include?(node.name) && node.block && @path.start_with?("spec/") &&
          (node.receiver.nil? || %w[RSpec ::RSpec].include?(constant_name(node.receiver)))
      end

      def within_example_group(node)
        previous = @described
        argument = node.arguments&.arguments&.first
        name = constant_name(argument)
        @described = [name, @nesting.reverse] if name
        yield
        @described = previous
      end

      def reference(node, kind)
        name = constant_name(node)
        if name
          references << Reference.new(kind, name, node.location.start_line, @nesting.reverse)
        else
          contextual_reference(node)
        end
      end

      def contextual_reference(node)
        parts = []
        root = node
        while root.is_a?(Prism::ConstantPathNode)
          parts.unshift(root.name)
          root = root.parent
        end
        prefix, scopes = contextual_owner(root)
        if prefix
          references << Reference.new(:contextual, [prefix, *parts].join("::"), node.location.start_line, scopes)
        else
          warnings << Diagnostic.new(@path, node.location.start_line, :dynamic_reference, "dynamic constant path")
          visit(root)
        end
      end

      def contextual_owner(root)
        return unless root.is_a?(Prism::CallNode) && !root.arguments && !root.block
        return @described if root.name == :described_class && !root.receiver
        if root.name == :class && root.receiver.is_a?(Prism::SelfNode) && @instance_owner
          [@instance_owner, []]
        end
      end

      def record_const_get(node)
        literal = node.arguments&.arguments&.first
        name = literal.unescaped if literal.is_a?(Prism::StringNode) || literal.is_a?(Prism::SymbolNode)
        prefix = constant_name(node.receiver)
        if name && !name.empty? && (prefix || !node.receiver || name.start_with?("::"))
          prefix = @nesting.last unless node.receiver
          prefix = nil if %w[Object ::Object].include?(prefix) || name.start_with?("::")
          scopes = (prefix && node.receiver) ? @nesting.reverse : []
          references << Reference.new(:dynamic, [prefix, name].compact.join("::"), node.location.start_line, scopes)
        else
          warnings << Diagnostic.new(@path, node.location.start_line, :unresolved_dynamic_reference, "unresolved const_get")
        end
      end
    end
  end
end
