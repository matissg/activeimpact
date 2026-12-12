# frozen_string_literal: true

require "digest"

module ActiveImpact
  class Audit
    Reference = Data.define(:kind, :name, :line, :scopes)

    class RubyFacts < Definitions
      EFFECTS = {
        write: %i[save save! create create! update update! update_columns destroy destroy! delete_all insert_all upsert touch],
        read: %i[where find find_by find_by! joins pluck exists? includes preload],
        enqueue: %i[perform_later perform_async],
        delivery: %i[deliver_later deliver_now],
        broadcast: %i[broadcast_replace_to broadcast_append_to broadcast_remove_to],
        lock: %i[with_lock lock!],
        event: %i[instrument]
      }.freeze
      EFFECT_BY_CALL = EFFECTS.flat_map { |kind, names| names.product([kind]) }.to_h.freeze
      attr_reader :references, :effects, :warnings, :metrics, :fingerprints

      def initialize(source, path)
        @path = path
        @references = []
        @effects = Set.new
        @warnings = []
        @metrics = []
        @fingerprints = {}
        @assignments = []
        @routes = RailsCalls.new(path, references, warnings)
        # A template runs inside a rendering method, where yield is valid.
        options = path.end_with?(".erb") ? {scopes: [[]]} : {}
        super(source, path, **options)
      end

      def constants
        declarations = entries.reject { |entry| entry.kind == :method || entry.namespace }
        (declarations.map(&:name) + @assignments).uniq
      end

      def visit_constant_write_node(node)
        @assignments << [*@nesting.last, node.name].join("::")
        super
      end

      def visit_constant_read_node(node)
        reference(node, :constant)
      end

      def visit_constant_path_node(node)
        reference(node, :constant)
      end

      def visit_def_node(node)
        previous = @decisions
        @decisions = 0
        index = entries.size
        super
        entry = entries[index]
        @metrics << {name: entry.name, line: entry.line, lines: entry.lines, decisions: @decisions}
        if entry.lines >= 3
          @fingerprints[entry.line] = Digest::SHA256.hexdigest(body_source(node))
        end
        @decisions = previous
      end

      %i[if unless while until for when in rescue rescue_modifier and or].each do |kind|
        define_method(:"visit_#{kind}_node") do |node|
          @decisions += 1 if @decisions
          super(node)
        end
      end

      def visit_call_node(node)
        effect = EFFECT_BY_CALL[node.name]
        effects << effect if effect
        @decisions += 1 if @decisions && node.safe_navigation?
        @routes.record(node) do
          if constant?(node.receiver)
            reference(node.receiver, effect || :call)
            visit(node.arguments)
            visit(node.block)
          else
            super
          end
        end
      end

      private

      def constant?(node)
        node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)
      end

      def reference(node, kind)
        name = node.is_a?(Prism::ConstantReadNode) ? node.name.to_s : node.full_name
        references << Reference.new(kind, name, node.location.start_line, @nesting.reverse)
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        warnings << "#{@path}:#{node.location.start_line}: dynamic constant path"
        visit(node.parent)
      end
    end
  end
end
