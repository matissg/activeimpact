# frozen_string_literal: true

require_relative "spec_inventory"

module ActiveImpact
  class Verification::SpecPlan
    SCHEMA_VERSION = 1
    attr_reader :targets, :unmapped, :mappings, :direct_targets, :additional_targets,
      :fallback_causes, :unsupported, :exclusions, :selection_evidence, :eligible_spec_count

    def initialize(root:, paths:, affected: [], predecessors: {})
      @inventory = Verification::SpecInventory.new(root)
      @paths = paths.uniq.sort
      @predecessors = predecessors
      initialize_selection_state
      plan_targets(affected)
    end

    private

    def initialize_selection_state
      @mappings = {}
      @selection_evidence = Hash.new { |hash, target| hash[target] = [] }
      @fallback_causes = []
      @seen_targets = Set.new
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
      @unmapped = @mappings.select { |path, specs| specs.empty? && @inventory.source_path?(path) }.keys
    end

    public

    def near_full?
      eligible_spec_count >= 20 && selected_share >= 0.8
    end

    def selected_share
      eligible_spec_count.zero? ? 0.0 : (targets.size.to_f / eligible_spec_count)
    end

    def overlap_count
      selection_evidence.count { |_target, evidence| evidence.uniq.size > 1 }
    end

    def to_h
      {
        schema_version: SCHEMA_VERSION,
        targets: targets, unmapped: unmapped, mappings: mappings,
        direct_targets: direct_targets.to_a.sort, additional_targets: additional_targets,
        direct_count: direct_targets.size, additional_count: additional_targets.size,
        selected_count: targets.size, eligible_spec_count: eligible_spec_count,
        selected_share: selected_share, near_full: near_full?,
        fallback_count: fallback_causes.size, fallback_causes: fallback_causes,
        overlap_count: overlap_count, unsupported: unsupported, exclusions: exclusions,
        selection_evidence: sorted_evidence
      }
    end

    def explanation_lines(limit: nil, path_limit: nil)
      paths = limit ? explanation_targets(limit) : targets
      paths.flat_map { |target| explain_target(target, representative: !limit.nil?, path_limit: path_limit) }
    end

    private

    def explanation_targets(limit)
      representative = [direct_targets.to_a.min, additional_targets.first].compact
      (representative + targets).uniq.first(limit)
    end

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
      unique = (targets.to_set - @seen_targets).size
      if match == :fallback
        @fallback_causes << {source: path, chosen: chosen, raw_match_count: targets.size,
          unique_contribution: unique, origin: origin}
      end
      targets.each do |target|
        @selection_evidence[target] << {source: path, origin: origin, match: match.to_s, chosen: chosen}
      end
      @seen_targets.merge(targets)
    end

    def sorted_evidence
      selection_evidence.keys.sort.to_h do |target|
        [target, selection_evidence[target].sort_by { |item| [item[:origin], item[:source], item[:match]] }]
      end
    end

    def explain_target(target, representative: false, path_limit: nil)
      evidence = selection_evidence[target]
      direct = evidence.select { |item| item[:origin] == "direct_change" }
      indirect = evidence.select { |item| item[:origin] == "reverse_dependency" }
      direct = direct.first(1) if representative
      direct.map { |item| direct_explanation(target, item) } + indirect_explanation(target, indirect, path_limit)
    end

    def direct_explanation(target, item)
      "#{target}: direct target for #{item[:source]} by #{match_label(item[:match])}."
    end

    def indirect_explanation(target, evidence, path_limit)
      return [] if evidence.empty?
      item, path = evidence.map { |row| [row, graph_path(row[:source])] }
        .min_by { |row, edges| [edges.size, row[:source], row[:match]] }
      lines = ["#{target}: additional target via #{item[:source]} (#{match_label(item[:match])})."]
      visible = path_limit ? path.first(path_limit) : path
      visible.each { |edge| lines << edge_explanation(edge) }
      lines << "  #{path.size - visible.size} caller links toward the changed seed omitted; use --verbose or --json for the full predecessor map." if visible.size < path.size
      lines << "File-level path does not prove runtime execution."
      lines
    end

    def graph_path(path)
      edges = []
      seen = Set.new
      while (edge = predecessor(path)) && seen.add?(path)
        edges << edge
        path = field(edge, :target)
      end
      edges
    end

    def predecessor(path)
      field(@predecessors, path)
    end

    def field(hash, key)
      hash[key] || hash[key.to_s]
    end

    def edge_explanation(edge)
      line = edge[:line] ? ":#{edge[:line]}" : " (location unavailable)"
      flags = [edge[:kind], edge[:detail], ("historical" if edge[:historical])].compact
      "  #{edge[:source]}#{line} --#{flags.join(" / ")}→ #{edge[:target]}"
    end

    def match_label(match)
      {"direct_spec" => "changed spec", "exact" => "exact spec convention", "fallback" => "directory fallback"}.fetch(match, match)
    end
  end
end
