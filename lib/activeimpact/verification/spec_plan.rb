# frozen_string_literal: true

require_relative "spec_inventory"
require_relative "recommendation"

module ActiveImpact
  class Verification::SpecPlan
    SCHEMA_VERSION = 1
    private_constant :SCHEMA_VERSION
    attr_reader :targets, :unmapped, :mappings, :direct_targets, :additional_targets,
      :fallback_causes, :unsupported, :unassessed_paths, :exclusions, :eligible_spec_count,
      :caller_overlap_count, :layout, :inventory

    def initialize(root:, paths:, affected: [], predecessors: {}, layout: nil)
      @layout = layout || ProjectLayout.new(root)
      @inventory = Verification::SpecInventory.new(root, layout: @layout)
      @paths = paths.uniq.sort
      @predecessors = predecessors
      initialize_selection_state
      plan_targets(affected)
    end

    private

    def initialize_selection_state
      @mappings = {}
      @selections = []
      @fallback_groups = {}
      @fallback_causes = []
      @seen_targets = Set.new
      @selection_facts = {changed: Set.new, exact: Set.new, caller_overlap: Set.new}
      @exclusions = []
      @unsupported = []
    end

    def plan_targets(affected)
      map_paths(@paths, "direct_change", fallback: true)
      @direct_targets = @seen_targets.dup
      map_paths((affected - @paths).uniq.sort, "reverse_dependency", fallback: false)
      @targets = @seen_targets.to_a.sort
      @additional_targets = (@seen_targets - @direct_targets).to_a.sort
      @eligible_spec_count = @inventory.specs.size
      unmapped = @mappings.select { |path, specs| specs.empty? && @inventory.source_path?(path) }.keys
      mapped = @mappings.select { |_, targets| targets.any? }.keys.to_set
      @predecessors.to_a.reverse_each { |path, edge| mapped << edge[:target] if mapped.include?(path) }
      @unmapped = unmapped - mapped.to_a
      @unassessed_paths = @unsupported.select { |path| layout.unsupported_executable?(path) }
      @caller_overlap_count = @selection_facts[:caller_overlap].size
    end

    public

    def near_full?
      eligible_spec_count >= 20 && selected_share >= 0.8
    end

    def selected_share = eligible_spec_count.zero? ? 0.0 : (targets.size.to_f / eligible_spec_count)

    def direct_breakdown
      changed = @selection_facts[:changed].size
      exact = (@selection_facts[:exact] - @selection_facts[:changed]).size
      {changed: changed, exact: exact, fallback: direct_targets.size - changed - exact}
    end

    def overlap_count
      seen, overlapping = Set.new, Set.new
      @selections.each do |targets, reasons|
        targets.each { |target| overlapping << target if !seen.add?(target) || reasons.size > 1 }
      end
      overlapping.size
    end

    def recommendation(scope, analysis_complete: true)
      Verification::Recommendation.build(self, scope, analysis_complete: analysis_complete)
    end

    def counts
      {direct_count: direct_targets.size, additional_count: additional_targets.size,
       selected_count: targets.size, eligible_spec_count: eligible_spec_count,
       selected_share: selected_share, near_full: near_full?,
       fallback_count: fallback_causes.size, overlap_count: overlap_count,
       fallback_raw_match_count: fallback_causes.sum { |row| row[:raw_match_count] },
       fallback_unique_contribution: fallback_causes.sum { |row| row[:unique_contribution] }}
    end

    def selection_evidence
      @selection_evidence ||= @selections.each_with_object({}) do |(targets, reasons), evidence|
        targets.each { |target| (evidence[target] ||= []).concat(reasons) }
      end
    end

    def to_h
      {schema_version: SCHEMA_VERSION, targets: targets, unmapped: unmapped, mappings: mappings,
       direct_targets: direct_targets.to_a.sort, additional_targets: additional_targets,
       fallback_causes: fallback_causes, unsupported: unsupported, exclusions: exclusions,
       unassessed_paths: unassessed_paths,
       selection_evidence: selection_evidence.keys.sort.to_h do |target|
         [target, selection_evidence[target].sort_by { |item| [item[:origin], item[:source], item[:match]] }]
       end}.merge(counts)
    end

    def reasons_for(target)
      @selections.flat_map { |targets, reasons| targets.include?(target) ? reasons : [] }
    end

    def explanation_for(reasons)
      reasons.select { |item| item[:origin] == "reverse_dependency" }
        .map { |row| [row, graph_path(row[:source])] }
        .min_by { |row, edges| [edges.size, row[:source], row[:match]] }
    end

    private

    def map_paths(paths, origin, fallback:)
      paths.each do |path|
        if (reason = @inventory.exclusion(path))
          @exclusions << {path: path, reason: reason} if origin == "direct_change"
          next
        end
        selection = @inventory.select(path, fallback: fallback)
        unless selection
          @unsupported << path if origin == "direct_change"
          next
        end
        targets, match, chosen = selection
        @mappings[path] = targets if origin == "direct_change" || targets.any?
        add_selection(path, origin, targets, match, chosen)
      end
    end

    def add_selection(path, origin, targets, match, chosen)
      return if targets.empty?
      if origin == "direct_change"
        @selection_facts[:changed].merge(targets) if match == :direct_spec
        @selection_facts[:exact].merge(targets) if match == :exact
      elsif origin == "reverse_dependency"
        @selection_facts[:caller_overlap].merge(targets.select { |target| @direct_targets.include?(target) })
      end
      reasons = if match == :fallback
        fallback_reasons(path, origin, targets, chosen)
      else
        register_targets(targets)
      end
      reasons << {source: path, origin: origin, match: match.to_s, chosen: chosen}
    end

    def fallback_reasons(path, origin, targets, chosen)
      unique = @fallback_groups.key?(chosen) ? 0 : targets.count { |target| !@seen_targets.include?(target) }
      @fallback_causes << {source: path, chosen: chosen, raw_match_count: targets.size,
        unique_contribution: unique, origin: origin}
      @fallback_groups[chosen] ||= register_targets(targets)
    end

    def register_targets(targets)
      reasons = []
      @selections << [targets, reasons]
      @seen_targets.merge(targets)
      reasons
    end

    def graph_path(path)
      edges = []
      seen = Set.new
      while (edge = @predecessors[path]) && seen.add?(path)
        edges << edge
        path = edge[:target]
      end
      edges
    end
  end
end
