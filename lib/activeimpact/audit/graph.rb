# frozen_string_literal: true

module ActiveImpact
  class Audit
    class Graph
      EDGE_KINDS = {partial: :render, template: :render, contextual: :dynamic}.freeze
      private_constant :EDGE_KINDS
      attr_reader :edges, :incoming, :outgoing

      def initialize(index, historical: {}, changed_paths: nil)
        @index = index
        @changed_paths = changed_paths&.to_set
        @unresolved_prefixes = []
        @templates = Templates.new(index.files, layout: index.layout)
        @owners = Hash.new { |hash, key| hash[key] = {} }
        index.files.each do |path, row|
          row[:constants].each { |name| @owners[name][path] = false } unless Audit.test?(path, layout: index.layout)
        end
        historical.each { |name, paths| paths.each { |path| @owners[name][path] = true unless @owners[name].key?(path) } }
        @edges = build_edges
        @incoming = edges.group_by { |edge| edge[:target] }
        @outgoing = edges.group_by { |edge| edge[:source] }
      end

      def reachable
        seeds = edges.filter_map { |edge| edge[:target] if %i[route scheduled].include?(edge[:kind]) }
        seeds.concat(@index.files.keys.select do |path|
          local = @index.layout.local_path(path)
          local.start_with?("exe/", "bin/", "config/initializers/")
        end)
        walk(seeds, @outgoing, :target) { |edge| edge[:kind] != :dynamic }
      end

      def affected_with_predecessors(paths)
        seen = paths.uniq.sort.to_set
        predecessors = {}
        queue = seen.to_a
        queue.each do |path|
          ordered_incoming(path).each do |edge|
            source = edge[:source]
            predecessors[source] ||= edge
            next unless seen.add?(source)
            queue << source
          end
        end
        warn_affected_prefixes(seen)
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
        current ? current.to_h { |target| [target, !@index.files.key?(target)] } : constant_owners(path, ref)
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
        matches = constant_owners(path, ref)
        @index.warn(path: path, line: ref.line, kind: :unresolved_constant, message: "unresolved constant #{ref.name}") if matches.empty?
        matches
      end

      def required_file(path, ref)
        directory = (ref.kind == :require) ? "lib" : File.dirname(path)
        feature = File.absolute_path("#{ref.name.delete_suffix(".rb")}.rb", "/#{directory}").delete_prefix("/")
        @index.files.key?(feature) ? [feature] : []
      end

      def constant_owners(path, ref)
        name = ref.name.delete_prefix("::")
        scopes = ref.name.start_with?("::") ? [] : ref.scopes
        scopes.each do |scope|
          qualified = "#{scope}::#{name}"
          return resolve_owners(path, ref, @owners[qualified]) if @owners.key?(qualified)
        end
        return resolve_owners(path, ref, @owners[name]) if @owners.key?(name)
        return {} if %i[dynamic contextual scheduled].include?(ref.kind)

        owners = prefix_owners(name, scopes)
        @unresolved_prefixes << {path: path, line: ref.line, name: ref.name, owners: owners.keys.sort} if owners.any?
        {}
      end

      def warn_affected_prefixes(affected)
        @unresolved_prefixes.each do |row|
          next unless affected.include?(row[:path]) || row[:owners].any? { |owner| affected.include?(owner) }
          @index.warn(path: row[:path], line: row[:line], kind: :unresolved_constant_prefix,
            message: "#{row[:name]} has no exact owner; a prefix matches #{row[:owners].join(", ")}")
        end
      end

      def prefix_owners(name, scopes)
        loop do
          name = name.rpartition("::").first
          return {} if name.empty?
          scopes.each do |scope|
            qualified = "#{scope}::#{name}"
            return @owners[qualified] if @owners.key?(qualified)
          end
          return @owners[name] if @owners.key?(name)
        end
      end

      def resolve_owners(source, ref, owners)
        roots = owners.keys.map { |path| @index.layout.owner(path) }.uniq
        return owners if roots.size <= 1
        if relevant_ambiguity?(source, owners.keys)
          @index.warn(path: source, line: ref.line, kind: :ambiguous_reference,
            message: "#{ref.name} has definitions in multiple project roots")
        end
        {}
      end

      def relevant_ambiguity?(source, owners)
        return true unless @changed_paths
        @changed_paths.include?(source) || owners.any? { |path| @changed_paths.include?(path) }
      end
    end
  end
end
