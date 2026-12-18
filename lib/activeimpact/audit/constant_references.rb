# frozen_string_literal: true

module ActiveImpact
  class Audit
    module ConstantReferences
      Lookup = Data.define(:owner, :offset, :phase, :guard)
      private_constant :Lookup

      def visit_program_node(node)
        @constant_body = node.statements
        super
      end

      def visit_def_node(node)
        previous = @receiver_lookup
        @receiver_lookup = node.receiver && [node.receiver.location.end_offset, @lookup_phase]
        within_lookup_phase(:deferred) { super }
      ensure
        @receiver_lookup = previous
      end

      def visit_block_node(node)
        within_lookup_phase((@lookup_phase == :deferred) ? :deferred : :uncertain) { super }
      end

      def visit_singleton_class_node(node)
        within_constant_body(node, own_singleton: !@singleton && node.expression.is_a?(Prism::SelfNode)) { super }
      end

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

      def visit_local_variable_write_node(node)
        @local_strings[node.name] = static_string(node.value) if @local_strings
        super
      end

      def visit_constant_read_node(node)
        reference(node, :constant)
      end

      def visit_constant_path_node(node)
        reference(node, :constant)
      end

      private

      def visit_type(node, kind)
        within_constant_body(node) { super }
      end

      def within_constant_body(node, own_singleton: false)
        previous = @constant_body, @own_singleton, @lookup_guard
        @lookup_guard = node.location.start_offset unless direct_statement?(node)
        @constant_body, @own_singleton = node.body, own_singleton
        within_lookup_phase(:eager) { yield }
      ensure
        @constant_body, @own_singleton, @lookup_guard = previous
      end

      def within_lookup_phase(phase)
        previous = @lookup_phase
        @lookup_phase = phase
        yield
      ensure
        @lookup_phase = previous
      end

      def direct_statement?(node)
        @constant_body.is_a?(Prism::StatementsNode) && @constant_body.body.include?(node)
      end

      def lookup_context(offset, phase)
        return if @nesting.empty? || (@singleton && !@own_singleton)
        owner = @singleton ? [:singleton, @nesting.last] : @nesting.last
        Lookup.new(owner, offset, phase, @lookup_guard)
      end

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

      def reference(node, kind, phase: @lookup_phase, offset: node.location.start_offset)
        name = constant_name(node)
        if name
          # A def receiver is evaluated where the method is defined.
          phase = @receiver_lookup.last if kind != :include && @receiver_lookup && offset < @receiver_lookup.first
          references << Reference.new(kind, name, node.location.start_line, @nesting.reverse, lookup_context(offset, phase))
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
        name = static_string(literal)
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

      def static_string(node)
        return node.unescaped if node.is_a?(Prism::StringNode) || node.is_a?(Prism::SymbolNode)
        return @local_strings&.[](node.name) if node.is_a?(Prism::LocalVariableReadNode)
        joined_static_string(node) if node.is_a?(Prism::CallNode)
      end

      def joined_static_string(node)
        return unless node.name == :join && node.block.nil? && node.receiver.is_a?(Prism::ArrayNode)
        arguments = node.arguments&.arguments || []
        return if arguments.size > 1
        separator = arguments.empty? ? "" : static_string(arguments.first)
        return if !arguments.empty? && separator.nil?
        parts = node.receiver.elements.map { |element| static_string(element) }
        return if parts.any?(&:nil?)
        parts.join(separator)
      end
    end
  end
end
