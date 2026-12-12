# frozen_string_literal: true

module ActiveImpact
  class Audit::Inspection
    EXCLUDED = %w[app/assets/ app/javascript/ spec/fixtures/ test/fixtures/].freeze

    def initialize(index:, graph:, classifier:)
      @index, @graph, @classifier = index, graph, classifier
    end

    def call(path)
      path = resolve(path)
      file = @index.files.fetch(path)
      incoming = @graph.incoming.fetch(path, [])
      outgoing = @graph.outgoing.fetch(path, [])
      plan = SpecPlan.new(root: @index.root, paths: [path])
      result(path, file, incoming, outgoing, plan)
    end

    private

    def result(path, file, incoming, outgoing, plan)
      {
        schema_version: 1,
        path: path, constants: file[:constants], classification: @classifier.call(path, file),
        incoming_production_callers: grouped(incoming.reject { |edge| Audit.test?(edge[:source]) }, :source),
        incoming_test_references: grouped(incoming.select { |edge| Audit.test?(edge[:source]) }, :source),
        outgoing_dependencies: grouped(outgoing, :target),
        reference_locations: locations(incoming, outgoing), spec_matches: plan.selection_evidence,
        fallback_causes: plan.fallback_causes, methods: ranked_methods(file),
        discovery: discovery(file), local_uncertainty: uncertainty(path)
      }
    end

    def resolve(path)
      raise ArgumentError, "inspect requires a file path" if path.to_s.empty?
      raise ArgumentError, "Unsafe inspect path" if path.to_s.split(/[\\\/]/).include?("..") || path.to_s.include?("\0")
      absolute = File.expand_path(path, @index.root)
      raise ArgumentError, "Inspect path is a directory" if absolute == @index.root && File.directory?(absolute)
      raise ArgumentError, "Inspect path is outside the analyzed root" unless absolute.start_with?("#{@index.root}/")
      relative = absolute.delete_prefix("#{@index.root}/")
      raise ArgumentError, "Inspect path crosses a symlink boundary" if symlink_path?(relative)
      raise ArgumentError, "Inspect path is a directory" if File.directory?(absolute)
      raise ArgumentError, "Inspect file does not exist" unless File.file?(absolute)
      raise ArgumentError, "Inspect path crosses a symlink boundary" unless File.realpath(absolute).start_with?("#{@index.root}/")
      validate_indexed(relative)
    rescue SystemCallError => error
      raise ArgumentError, "Cannot inspect path: #{error.message}"
    end

    def validate_indexed(path)
      return path if @index.files.key?(path)
      reason = (EXCLUDED.any? { |prefix| path.start_with?(prefix) }) ? "Inspect path is excluded from analysis" : "Inspect path has an unsupported file type"
      raise ArgumentError, reason
    end

    def symlink_path?(path)
      current = @index.root
      path.split("/").any? do |part|
        current = File.join(current, part)
        File.symlink?(current)
      end
    end

    def grouped(edges, key)
      edges.group_by { |edge| edge[key] }.sort.to_h do |path, rows|
        [path, rows.map { |edge| location(edge) }]
      end
    end

    def locations(incoming, outgoing)
      rows = incoming.map { |edge| location(edge, "incoming") } + outgoing.map { |edge| location(edge, "outgoing") }
      rows.sort_by { |edge| [edge[:direction], edge[:source], edge[:target], edge[:line] || 0, edge[:kind].to_s] }
    end

    def location(edge, direction = "reference")
      edge.merge(direction: direction)
    end

    def ranked_methods(file)
      file[:methods].sort_by { |method| [-method[:decisions], -method[:lines], method[:line], method[:name]] }
    end

    def discovery(file)
      {file_complete: !file[:incomplete], project_complete: @index.files.values.none? { |row| row[:incomplete] },
       warning_count: @index.warning_details.uniq.size}
    end

    def uncertainty(path)
      @index.warning_details.uniq.select { |warning| warning.path == path }.map(&:to_h)
    end
  end
end
