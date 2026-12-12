# frozen_string_literal: true

module ActiveImpact
  class Audit
    class Graph
      EDGE_KINDS = {partial: :render, template: :render, contextual: :dynamic}.freeze
      attr_reader :edges, :incoming

      def initialize(index, historical: {})
        @index = index
        @templates = Templates.new(index.files)
        @owners = Hash.new { |hash, key| hash[key] = [] }
        index.files.each do |path, row|
          row[:constants].each { |name| @owners[name] << path } unless Audit.test?(path)
        end
        historical.each { |name, paths| @owners[name] |= paths }
        @edges = build_edges
        @incoming = edges.group_by { |edge| edge[:target] }
        @outgoing = edges.group_by { |edge| edge[:source] }
      end

      def reachable
        seeds = edges.filter_map { |edge| edge[:target] if %i[route scheduled].include?(edge[:kind]) }
        seeds.concat(@index.files.keys.select { |path| path.start_with?("exe/", "bin/", "config/initializers/") })
        walk(seeds, @outgoing, :target) { |edge| edge[:kind] != :dynamic }
      end

      def affected(paths)
        walk(paths, incoming, :source) { true }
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

      def build_edges
        result = []
        @index.references.each do |path, refs|
          refs.each do |ref|
            targets(path, ref).each do |target|
              next if target == path
              kind = EDGE_KINDS.fetch(ref.kind, ref.kind)
              result << {source: path, line: ref.line, target: target, kind: kind, detail: ref.name}
            end
          end
        end
        @templates.each_owner do |source, target, kind, line|
          result << {source: source, line: line, target: target, kind: kind, detail: target}
        end
        result.uniq
      end

      def targets(path, ref)
        case ref.kind
        when :require, :require_relative
          required_file(path, ref)
        when :contextual
          matches = constant_paths(ref)
          @index.warnings << "#{path}:#{ref.line}: unresolved constant #{ref.name}" if matches.empty?
          matches
        when :route
          @index.files.key?(ref.name) ? [ref.name] : []
        when :partial, :template, :layout
          @templates.render_targets(path, ref.name, ref.kind)
        else
          constant_paths(ref)
        end
      end

      def required_file(path, ref)
        directory = (ref.kind == :require) ? "lib" : File.dirname(path)
        feature = File.absolute_path("#{ref.name.delete_suffix(".rb")}.rb", "/#{directory}").delete_prefix("/")
        @index.files.key?(feature) ? [feature] : []
      end

      def constant_paths(ref)
        name = ref.name.delete_prefix("::")
        scopes = ref.name.start_with?("::") ? [] : ref.scopes
        loop do
          scopes.each do |scope|
            qualified = "#{scope}::#{name}"
            return @owners[qualified] if @owners.key?(qualified)
          end
          return @owners[name] if @owners.key?(name)
          return [] if !name.include?("::") || %i[dynamic contextual scheduled].include?(ref.kind)
          name = name.rpartition("::").first
        end
      end
    end
  end
end
