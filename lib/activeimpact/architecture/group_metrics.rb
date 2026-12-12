# frozen_string_literal: true

require_relative "../size_check"
require_relative "source_group"
require_relative "review_leads"

module ActiveImpact
  module Architecture
    class GroupMetrics
      def initialize(files, edges)
        @files, @edges = files, edges
        @by_path = files.to_h { |file| [file[:path], file] }
        @groups = Hash.new { |hash, name| hash[name] = [] }
        @parents = Hash.new { |hash, name| hash[name] = [] }
        files.each { |file| add_file(file) }
        initialize_relationships
        collect_relationships
      end

      def to_h
        links = relationships
        {
          groups: group_summaries, parent_totals: parent_summaries,
          relationships: links, test_relationships: test_relationships,
          review_leads: ReviewLeads.new(@files, links, @file_callers).to_a
        }
      end

      private

      def initialize_relationships
        @production = Hash.new { |hash, name| hash[name] = Set.new }
        @dynamic = Hash.new { |hash, name| hash[name] = Set.new }
        @static_in = Hash.new { |hash, name| hash[name] = Set.new }
        @static_out = Hash.new { |hash, name| hash[name] = Set.new }
        @dynamic_in = Hash.new { |hash, name| hash[name] = Set.new }
        @dynamic_out = Hash.new { |hash, name| hash[name] = Set.new }
        @test_incoming = Hash.new { |hash, name| hash[name] = Set.new }
        @test_outgoing = Hash.new { |hash, name| hash[name] = Set.new }
        @file_callers = Hash.new { |hash, name| hash[name] = Set.new }
      end

      def add_file(file)
        group = SourceGroup.for(file[:path])
        @groups[group] << file
        SourceGroup.parents(group).each { |parent| @parents[parent] << file }
      end

      def collect_relationships
        @edges.each do |edge|
          source, target = edge.values_at(:source, :target)
          next unless @by_path.key?(source)
          SourceGroup.test?(source) ? add_test_edge(source, target) : add_production_edge(edge, target)
        end
      end

      def add_test_edge(source, target)
        @test_outgoing[SourceGroup.for(source)] << target
        @test_incoming[SourceGroup.for(target)] << source if @by_path.key?(target)
      end

      def add_production_edge(edge, target)
        @file_callers[target] << edge[:source] if @by_path.key?(target) && !SourceGroup.test?(target)
        add_group_relationship(edge) unless SourceGroup.test?(target)
      end

      def add_group_relationship(edge)
        from, to = SourceGroup.for(edge[:source]), SourceGroup.for(edge[:target])
        return if from == to
        evidence, outgoing, incoming = relationship_indexes(edge[:kind])
        evidence[from] << [to, edge[:source], edge[:target]]
        outgoing[from] << to
        incoming[to] << from
      end

      def relationship_indexes(kind)
        (kind == :dynamic) ? [@dynamic, @dynamic_out, @dynamic_in] : [@production, @static_out, @static_in]
      end

      def group_summaries
        @groups.keys.sort.to_h { |name| [name, group_summary(name, @groups[name])] }
      end

      def group_summary(name, files)
        file_metrics(files).merge(
          max_method: max_method(files), incoming_static_groups: related(@static_in, name),
          outgoing_static_groups: related(@static_out, name),
          incoming_dynamic_groups: related(@dynamic_in, name), outgoing_dynamic_groups: related(@dynamic_out, name),
          test_incoming_files: @test_incoming[name].size, test_outgoing_files: @test_outgoing[name].size
        )
      end

      def max_method(files)
        method = files.flat_map { |file| file[:methods].map { |item| item.merge(path: file[:path]) } }
          .min_by { |item| [-item[:decisions], -item[:lines], item[:path], item[:name]] }
        method && {path: method[:path], line: method[:line], name: method[:name],
                   decisions: method[:decisions], body_lines: method[:lines]}
      end

      def file_metrics(files)
        metrics = {files: files.size, physical_lines: 0, ruby_files: 0, ruby_lines: 0,
                   template_files: 0, template_lines: 0, methods: 0, long_methods: 0, max_decisions: 0}
        files.each { |file| add_file_metrics(metrics, file) }
        metrics
      end

      def add_file_metrics(metrics, file)
        metrics[:physical_lines] += file[:lines]
        return add_template_metrics(metrics, file) if SourceGroup.template?(file[:path])
        add_ruby_metrics(metrics, file) if SourceGroup.ruby?(file[:path])
      end

      def add_template_metrics(metrics, file)
        metrics[:template_files] += 1
        metrics[:template_lines] += file[:lines]
      end

      def add_ruby_metrics(metrics, file)
        metrics[:ruby_files] += 1
        metrics[:ruby_lines] += file[:lines]
        metrics[:methods] += file[:methods].size
        metrics[:long_methods] += file[:methods].count { |method| method[:lines] > SizeCheck::METHOD_LIMIT }
        metrics[:max_decisions] = [metrics[:max_decisions], file[:methods].map { |method| method[:decisions] }.max || 0].max
      end

      def related(index, name)
        index[name].to_a.sort
      end

      def relationships
        rows = relation_rows(@production, :static) + relation_rows(@dynamic, :dynamic)
        rows.uniq.sort_by { |row| row.values_at(:from, :to, :evidence) }
      end

      def relation_rows(by_group, evidence)
        by_group.flat_map do |from, rows|
          rows.map { |to, _source, _target| {from: from, to: to, evidence: evidence} }
        end
      end

      def test_relationships
        rows = @test_incoming.flat_map do |to, sources|
          sources.map { |source| {from: SourceGroup.for(source), to: to} }
        end
        rows.uniq.sort_by { |row| row.values_at(:from, :to) }
      end

      def parent_summaries
        @parents.keys.sort.to_h { |name| [name, file_metrics(@parents[name])] }
      end
    end
  end
end
