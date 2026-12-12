# frozen_string_literal: true

module ActiveImpact
  class Definitions < Prism::Visitor
    Definition = Data.define(:kind, :name, :line, :lines, :namespace)
    attr_reader :entries

    def initialize(source, path, **options)
      parsed = Prism.parse(source, filepath: path, **options)
      raise ArgumentError, "#{path}: #{parsed.errors.first.message}" unless parsed.success?

      @entries = []
      @nesting = []
      visit(parsed.value)
    end

    def visit_class_node(node)
      visit(node.superclass)
      visit_type(node, :class)
    end

    def visit_module_node(node)
      visit_type(node, :module)
    end

    def visit_singleton_class_node(node)
      previous = @singleton
      @singleton = owner_name(node.expression)
      visit(node.body)
      @singleton = previous
    end

    def visit_def_node(node)
      receiver = node.receiver
      target = receiver ? owner_name(receiver) : @singleton
      name = target ? "#{target}.#{node.name}" : "#{owner}##{node.name}"
      measure(node, :method, name)
      super
    end

    private

    def owner
      @nesting.last || ""
    end

    # Receiver expressions can include arbitrary source text and literal values.
    def owner_name(node)
      case node
      when Prism::SelfNode then owner
      when Prism::ConstantPathNode then node.full_name
      when Prism::CallNode then node.variable_call? ? node.name.to_s : "<dynamic>"
      when Prism::ConstantReadNode, Prism::LocalVariableReadNode, Prism::InstanceVariableReadNode,
           Prism::ClassVariableReadNode, Prism::GlobalVariableReadNode
        node.name.to_s
      else
        "<dynamic>"
      end
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      "<dynamic>::#{node.name}"
    end

    def visit_type(node, kind)
      name = owner_name(node.constant_path)
      full_name = (owner.empty? || name.start_with?("::")) ? name.delete_prefix("::") : "#{owner}::#{name}"
      measure(node, kind, full_name)
      previous = @singleton
      @singleton = nil
      @nesting << full_name
      visit(node.body)
      @nesting.pop
      @singleton = previous
    end

    def namespace?(node)
      return false unless node.is_a?(Prism::ModuleNode) && node.body.is_a?(Prism::StatementsNode)
      node.body.body.all? { |statement| statement.is_a?(Prism::ClassNode) || statement.is_a?(Prism::ModuleNode) }
    end

    def measure(node, kind, name)
      length = body_source(node).each_line.count { |line| !line.lstrip.start_with?("#") && !line.strip.empty? }
      entries << Definition.new(kind, name, node.location.start_line, length, namespace?(node))
    end

    def body_source(node)
      body = node.body
      return "" unless body
      return body.slice unless body.is_a?(Prism::BeginNode) && !body.begin_keyword_loc

      # For an implicit begin, Prism spans the entire declaration including def and end.
      first = body.statements || body.rescue_clause || body.ensure_clause
      first.location.join(body.end_keyword_loc).slice.delete_suffix("end")
    end
  end
end
