# frozen_string_literal: true

module ActiveImpact
  class Audit
    class Graph
      EDGE_KINDS = {partial: :render, template: :render, contextual: :dynamic}.freeze
      private_constant :EDGE_KINDS
      attr_reader :edges, :incoming, :outgoing

      def initialize(index, historical: {})
        @index = index
        @templates = Templates.new(index.files)
        @owners = Hash.new { |hash, key| hash[key] = {} }
        index.files.each do |path, row|
          row[:constants].each { |name| @owners[name][path] = false } unless Audit.test?(path)
        end
        historical.each { |name, paths| paths.each { |path| @owners[name][path] = true unless @owners[name].key?(path) } }
        @edges = build_edges
        @incoming = edges.group_by { |edge| edge[:target] }
        @outgoing = edges.group_by { |edge| edge[:source] }
      end

      def reachable
        seeds = edges.filter_map { |edge| edge[:target] if %i[route scheduled].include?(edge[:kind]) }
        seeds.concat(@index.files.keys.select { |path| path.start_with?("exe/", "bin/", "config/initializers/") })
        walk(seeds, @outgoing, :target) { |edge| edge[:kind] != :dynamic }
      end

      def affected_with_predecessors(paths)
        seen = paths.uniq.sort.to_set
        predecessors = {}
        queue = seen.to_a
        queue.each do |path|
          ordered_incoming(path).each do |edge|
            source = edge[:source]
            next unless seen.add?(source)
            predecessors[source] = edge
            queue << source
          end
        end
        [seen, predecessors]
      end

      private

      def walk(seeds, adjacency, direction)
        seen = seeds.to_set
        queue = seen.to_a
        queue.each do |path|
          adjacency.fetch(path, []).each do |edge|
            neighbor = edge[direction]
            queue << neighbor if yield(edge) && seen.add?(neighbor)
          end
        end
        seen
      end

      def ordered_incoming(path)
        incoming.fetch(path, []).sort_by { |edge| [edge[:source], edge[:line] || 0, edge[:kind].to_s, edge[:detail].to_s] }
      end

      def build_edges
        (reference_edges + template_edges).uniq
      end

      def reference_edges
        @index.references.flat_map do |path, refs|
          refs.flat_map { |ref| targets(path, ref).filter_map { |target, historical| edge(path, ref, target, historical) } }
        end
      end

      def edge(path, ref, target, historical)
        return if target == path
        {source: path, line: ref.line, target: target, kind: EDGE_KINDS.fetch(ref.kind, ref.kind),
         detail: ref.name, historical: historical}
      end

      def template_edges
        edges = []
        @templates.each_owner do |source, target, kind, line|
          edges << {source: source, line: line, target: target, kind: kind, detail: target,
            historical: !@index.files.key?(target)}
        end
        edges
      end

      def targets(path, ref)
        return contextual_targets(path, ref) if ref.kind == :contextual
        current = current_path_targets(path, ref)
        current ? current.to_h { |target| [target, !@index.files.key?(target)] } : constant_owners(ref)
      end

      def current_path_targets(path, ref)
        case ref.kind
        when :require, :require_relative
          required_file(path, ref)
        when :route
          @index.files.key?(ref.name) ? [ref.name] : []
        when :partial, :template, :layout
          @templates.render_targets(path, ref.name, ref.kind)
        end
      end

      def contextual_targets(path, ref)
        matches = constant_owners(ref)
        @index.warn(path: path, line: ref.line, kind: :unresolved_constant, message: "unresolved constant #{ref.name}") if matches.empty?
        matches
      end

      def required_file(path, ref)
        directory = (ref.kind == :require) ? "lib" : File.dirname(path)
        feature = File.absolute_path("#{ref.name.delete_suffix(".rb")}.rb", "/#{directory}").delete_prefix("/")
        @index.files.key?(feature) ? [feature] : []
      end

      def constant_owners(ref)
        name = ref.name.delete_prefix("::")
        scopes = ref.name.start_with?("::") ? [] : ref.scopes
        loop do
          scopes.each do |scope|
            qualified = "#{scope}::#{name}"
            return @owners[qualified] if @owners.key?(qualified)
          end
          return @owners[name] if @owners.key?(name)
          return {} if !name.include?("::") || %i[dynamic contextual scheduled].include?(ref.kind)
          name = name.rpartition("::").first
        end
      end
    end
  end
end
