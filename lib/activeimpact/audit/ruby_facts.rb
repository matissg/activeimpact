# frozen_string_literal: true

require "digest"
require_relative "constant_references"

module ActiveImpact
  class Audit
    Reference = Data.define(:kind, :name, :line, :scopes, :lookup) do
      def initialize(kind:, name:, line:, scopes:, lookup: nil)
        super
      end
    end

    class RubyFacts < Definitions
      include ConstantReferences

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
      private_constant :EFFECTS, :EFFECT_BY_CALL
      attr_reader :references, :effects, :warnings, :metrics, :fingerprints

      def initialize(source, path, layout: nil)
        @path = path
        @layout = layout
        @references = []
        @effects = Set.new
        @warnings = []
        @metrics = []
        @fingerprints = {}
        @local_strings = nil
        @assignments = []
        @routes = RailsCalls.new(path, references, warnings, layout: layout)
        # A template runs inside a rendering method, where yield is valid.
        options = path.end_with?(".erb") ? {scopes: [[]]} : {}
        super(source, path, **options)
      end

      def constants
        declarations = entries.reject { |entry| entry.kind == :method || entry.namespace }
        (declarations.map(&:name) + @assignments).uniq
      end

      def visit_def_node(node)
        previous_owner = @instance_owner
        @instance_owner = (node.receiver || @singleton) ? nil : @nesting.last
        previous = @decisions
        @decisions = 0
        index = entries.size
        with_local_strings { super }
        entry = entries[index]
        @metrics << {name: entry.name, line: entry.line, lines: entry.lines, decisions: @decisions}
        if entry.lines >= 3
          @fingerprints[entry.line] = Digest::SHA256.hexdigest(body_source(node))
        end
        @decisions = previous
        @instance_owner = previous_owner
      end

      %i[if unless while until for when in rescue rescue_modifier and or].each do |kind|
        define_method(:"visit_#{kind}_node") do |node|
          @local_strings&.clear
          @decisions += 1 if @decisions
          super(node)
          @local_strings&.clear
        end
      end

      def visit_block_node(node)
        super
      ensure
        @local_strings&.clear
      end

      def visit_call_node(node)
        return within_example_group(node) { super } if example_group?(node)
        return visit_included_constants(node) if node.name == :include && node.receiver.nil?
        record_const_get(node) if node.name == :const_get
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

      def visit_included_constants(node)
        phase = direct_statement?(node) ? :eager : :uncertain
        (node.arguments&.arguments || []).each do |argument|
          if constant?(argument)
            reference(argument, :include, phase: phase, offset: node.location.end_offset)
          else
            visit(argument)
          end
        end
        visit(node.block)
      end

      def with_local_strings
        previous = @local_strings
        @local_strings = {}
        yield
      ensure
        @local_strings = previous
      end
    end
  end
end
