# frozen_string_literal: true

require_relative "../activeimpact"
require_relative "audit/diagnostic"
require_relative "audit/rails_calls"
require_relative "audit/ruby_facts"
require_relative "audit/index"
require_relative "audit/templates"
require_relative "audit/graph"
require_relative "architecture/source_group"
require_relative "architecture/review_leads"
require_relative "architecture/group_metrics"
require_relative "architecture/overview"
require_relative "architecture/snapshot"
require_relative "architecture/comparison"
require_relative "audit/inspection"

module ActiveImpact
  class Audit
    SCHEMA_VERSION = 1
    LIMITATIONS = [
      "Static evidence requires manual review before removal. Absence of a reference cannot establish non-use.",
      "Routes, templates, scheduled jobs and call effects use bounded conventions. Dynamic dispatch can hide callers.",
      "Reachability is file-level. A branch count or repeated method body does not establish a defect."
    ].freeze

    def self.test?(path)
      Architecture::SourceGroup.test?(path)
    end

    def self.impact(changes, index: nil)
      index ||= Index.new(changes.root)
      historical = Hash.new { |hash, name| hash[name] = [] }
      changes.previous_sources.each do |path, source|
        RubyFacts.new(source, path).constants.each { |name| historical[name] << path }
      rescue ArgumentError => error
        index.warn(path: path, kind: :baseline_parse, message: "Baseline #{error.message}")
      end
      graph = Graph.new(index, historical: historical)
      affected, predecessors = graph.affected_with_predecessors(changes.paths)
      edges = graph.edges.select { |edge| affected.include?(edge[:target]) }
      complete = index.files.values.none? { |file| file[:incomplete] } &&
        index.warning_details.none? { |warning| warning.kind == :baseline_parse }
      {affected: affected.to_a.sort, edges: edges, warnings: index.warnings.uniq,
       predecessors: predecessors, complete: complete, warning_details: index.warning_details.uniq.map(&:to_h),
       limitations: LIMITATIONS}
    end

    def initialize(root)
      @index = Index.new(root)
      @graph = Graph.new(@index)
      @reachable = @graph.reachable
    end

    def report
      files = @index.files.map do |path, row|
        row.merge(classification: classification(path, row), **file_relationship_counts(path))
      end
      complete = files.none? { |file| file[:incomplete] }
      architecture = ::ActiveImpact::Architecture::Overview.new(files: files, edges: @graph.edges, duplicates: @index.duplicates,
        diagnostics: @index.warning_details.uniq.map(&:to_h), complete: complete,
        provenance: ::ActiveImpact::Architecture::Overview.provenance(@index.root)).to_h
      {
        schema_version: SCHEMA_VERSION,
        complete: complete,
        files: files, edges: @graph.edges, duplicates: @index.duplicates,
        warnings: @index.warnings.uniq, warning_details: @index.warning_details.uniq.map(&:to_h),
        architecture: architecture, limitations: LIMITATIONS
      }
    end

    def inspect_file(path)
      result = Inspection.new(index: @index, graph: @graph, classifier: method(:classification)).call(path)
      require_relative "verification/spec_plan"
      plan = Verification::SpecPlan.new(root: @index.root, paths: [result[:path]])
      result.merge(spec_matches: plan.selection_evidence, fallback_causes: plan.fallback_causes)
    end

    private

    def file_relationship_counts(path)
      incoming = @graph.incoming.fetch(path, [])
      outgoing = @graph.outgoing.fetch(path, [])
      {
        production_caller_files: incoming.reject { |edge| Audit.test?(edge[:source]) }.map { |edge| edge[:source] }.uniq.size,
        production_dependency_files: outgoing.reject { |edge| Audit.test?(edge[:target]) }.map { |edge| edge[:target] }.uniq.size,
        test_reference_files: incoming.select { |edge| Audit.test?(edge[:source]) }.map { |edge| edge[:source] }.uniq.size
      }
    end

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
