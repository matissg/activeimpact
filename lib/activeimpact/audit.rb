# frozen_string_literal: true

require_relative "audit/rails_calls"
require_relative "audit/ruby_facts"
require_relative "audit/index"
require_relative "audit/templates"
require_relative "audit/graph"

module ActiveImpact
  class Audit
    LIMITATIONS = [
      "Static evidence requires manual review before removal. Absence of a reference cannot establish non-use.",
      "Routes, templates, scheduled jobs and call effects use bounded conventions. Dynamic dispatch can hide callers.",
      "Reachability is file-level. A branch count or repeated method body does not establish a defect."
    ].freeze

    def self.test?(path)
      path.start_with?("spec/", "test/")
    end

    def self.impact(changes)
      index = Index.new(changes.root)
      historical = Hash.new { |hash, name| hash[name] = [] }
      changes.previous_sources.each do |path, source|
        RubyFacts.new(source, path).constants.each { |name| historical[name] << path }
      rescue ArgumentError => error
        index.warnings << "Baseline #{error.message}"
      end
      graph = Graph.new(index, historical: historical)
      affected = graph.affected(changes.paths)
      edges = graph.edges.select { |edge| affected.include?(edge[:target]) }
      {affected: affected.to_a.sort, edges: edges, warnings: index.warnings.uniq, limitations: LIMITATIONS}
    end

    def initialize(root)
      @index = Index.new(root)
      @graph = Graph.new(@index)
      @reachable = @graph.reachable
    end

    def report
      files = @index.files.map do |path, row|
        row.merge(classification: classification(path, row))
      end
      {
        complete: files.none? { |file| file[:incomplete] },
        files: files, edges: @graph.edges, duplicates: @index.duplicates,
        warnings: @index.warnings.uniq, limitations: LIMITATIONS
      }
    end

    private

    def classification(path, row)
      return :incomplete if row[:incomplete]
      return :test if Audit.test?(path)
      return :entrypoint_reachable if @reachable.include?(path)
      incoming = @graph.incoming.fetch(path, [])
      production = incoming.reject { |edge| Audit.test?(edge[:source]) }
      return :structural_reference if production.any? { |edge| edge[:kind] != :dynamic }
      return :dynamic_only if production.any?
      return :framework_convention if framework?(path)
      return :spec_only if incoming.any?
      :no_reference_in_scope
    end

    def framework?(path)
      path.start_with?("config/", "db/", "app/helpers/", "app/channels/", "app/views/layouts/", "app/views/devise/") ||
        (path.start_with?("lib/tasks/") && path.end_with?(".rake")) ||
        File.basename(path).start_with?("application_", "base_")
    end
  end
end
