# frozen_string_literal: true

require "open3"
require_relative "../size_check"
require_relative "../version"
require_relative "group_metrics"

module ActiveImpact
  module Architecture
    class Overview
      SCHEMA_VERSION = 1
      METRICS_VERSION = "1"

      def self.provenance(root)
        revision, _error, status = Open3.capture3("git", "--no-optional-locks", "rev-parse", "HEAD", chdir: root)
        return {revision: nil, state: "unknown"} unless status.success?
        changes, _error, status = Open3.capture3("git", "--no-optional-locks", "status", "--porcelain=v1", "--untracked-files=normal", "--", ".", chdir: root)
        {revision: revision.strip, state: if status.success?
                                            changes.empty? ? "clean" : "dirty"
                                          else
                                            "unknown"
                                          end}
      rescue SystemCallError
        {revision: nil, state: "unknown"}
      end

      def initialize(files:, edges:, duplicates:, diagnostics:, complete:, provenance:, layout: nil)
        @files, @duplicates, @diagnostics = files, duplicates, diagnostics
        @complete, @provenance = complete, provenance
        @layout = layout
        @groups = GroupMetrics.new(files, edges, layout: layout).to_h
      end

      def to_h
        {
          schema_version: SCHEMA_VERSION, analyzer_version: VERSION,
          snapshot_kind: "complete_architecture",
          scope: "project-relative-index-v1", grouping: SourceGroup::GROUPING_ID,
          project_roots: @layout ? @layout.roots : ["."],
          layout_omissions: @layout ? @layout.omissions : [],
          metrics_version: METRICS_VERSION, complete: @complete,
          warnings: warning_counts, provenance: @provenance, totals: totals,
          groups: @groups[:groups], parent_totals: @groups[:parent_totals],
          relationships: @groups[:relationships], test_relationships: @groups[:test_relationships],
          duplicates: duplicate_summary, reachability: reachability,
          review_leads: @groups[:review_leads], observation_counts: observation_counts
        }
      end

      private

      def totals
        {
          indexed_files: @files.size, physical_lines: @files.sum { |row| row[:lines] },
          application: category_totals { |path| local(path).start_with?("app/") && SourceGroup.ruby?(path, layout: @layout) },
          library: category_totals { |path| local(path).start_with?("lib/") && SourceGroup.ruby?(path, layout: @layout) },
          tests: category_totals { |path| SourceGroup.test?(path, layout: @layout) },
          specs: category_totals { |path| @layout ? @layout.spec?(path) : path.start_with?("spec/") && path.end_with?("_spec.rb") },
          test_support: category_totals { |path| test_support?(path) },
          templates: category_totals { |path| SourceGroup.template?(path) },
          configuration: category_totals { |path| local(path).start_with?("config/") },
          migrations: category_totals { |path| local(path).start_with?("db/migrate/") },
          other: category_totals { |path| other_input?(path) },
          methods: @files.sum { |row| SourceGroup.ruby?(row[:path], layout: @layout) ? row[:methods].size : 0 },
          long_methods: long_method_count
        }
      end

      def category_totals
        rows = @files.select { |row| yield(row[:path]) }
        {files: rows.size, physical_lines: rows.sum { |row| row[:lines] }}
      end

      def long_method_count
        @files.sum do |row|
          next 0 unless SourceGroup.ruby?(row[:path], layout: @layout)
          row[:methods].count { |method| method[:lines] > SizeCheck::METHOD_LIMIT }
        end
      end

      def other_input?(path)
        local = local(path)
        !SourceGroup.test?(path, layout: @layout) && !SourceGroup.template?(path) &&
          !local.start_with?("app/", "lib/", "config/", "db/migrate/")
      end

      def test_support?(path)
        local = local(path)
        local.start_with?("spec/") && !local.end_with?("_spec.rb") ||
          local.start_with?("test/support/", "test/fixtures/")
      end

      def local(path)
        @layout ? @layout.local_path(path) : path
      end

      def warning_counts
        @diagnostics.map { |warning| warning[:kind] }.tally.transform_keys(&:to_s).sort.to_h
      end

      def duplicate_summary
        examples = @duplicates.first(3)
        {groups: @duplicates.size, examples: examples, examples_omitted: @duplicates.size - examples.size}
      end

      def observation_counts
        {
          groups: @groups[:groups].size, parent_totals: @groups[:parent_totals].size,
          relationships: @groups[:relationships].size, test_relationships: @groups[:test_relationships].size,
          warning_kinds: warning_counts.size, review_leads: @groups[:review_leads].size
        }
      end

      def reachability
        counts = @files.map { |file| file[:classification] }.tally
        {reachable: counts.fetch(:entrypoint_reachable, 0), dynamic_only: counts.fetch(:dynamic_only, 0),
         spec_only: counts.fetch(:spec_only, 0), without_references: counts.fetch(:no_reference_in_scope, 0)}
      end
    end
  end
end
