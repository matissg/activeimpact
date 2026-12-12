# frozen_string_literal: true

module ActiveImpact
  class SpecPlan
    EXCLUDED = %w[spec/support/ spec/factories/ spec/fixtures/].freeze
    attr_reader :targets, :unmapped, :mappings

    def initialize(changes, affected: [])
      @specs = Dir.glob("spec/**/*_spec.rb", base: changes.root).reject do |path|
        file = File.join(changes.root, path)
        path.start_with?(*EXCLUDED) || File.symlink?(file) || !File.file?(file)
      end.to_set
      @by_directory = group_by_directory
      @mappings = {}
      map_paths(changes.paths, affected)
      @targets = mappings.values.flatten.uniq.sort
      @unmapped = mappings.select { |_, specs| specs.empty? }.keys
    end

    def to_h
      {targets: targets, unmapped: unmapped, mappings: mappings}
    end

    private

    def map_paths(paths, affected)
      paths.each do |path|
        matches = select_specs(path)
        @mappings[path] = matches if matches
      end
      (affected - paths).each do |path|
        matches = select_specs(path, fallback: false)
        @mappings[path] = matches if matches&.any?
      end
    end

    def group_by_directory
      groups = Hash.new { |hash, dir| hash[dir] = [] }
      @specs.each do |spec|
        dir = File.dirname(spec)
        until dir == "spec"
          groups[dir] << spec
          dir = File.dirname(dir)
        end
      end
      groups
    end

    def select_specs(path, fallback: true)
      return [path] if @specs.include?(path)
      return unless path.start_with?("app/", "lib/")

      stems = spec_stems(path)
      return if stems.empty?
      exact = stems.map { |stem| "#{stem}_spec.rb" }.select { |spec| @specs.include?(spec) }
      return exact if exact.any? || !fallback
      fallback_specs(stems, path)
    end

    def fallback_specs(stems, path)
      directories = stems + stems.map { |stem| File.dirname(stem) }
      directories << stems.first.split("/").first(2).join("/") if path.start_with?("app/")
      directories.uniq.each do |dir|
        next if dir == "spec"
        return @by_directory[dir] if @by_directory.key?(dir)
        return ["#{dir}_spec.rb"] if @specs.include?("#{dir}_spec.rb")
      end
      []
    end

    def spec_stems(path)
      case path
      when %r{\Aapp/controllers/(.+)_controller\.rb\z}
        ["spec/requests/#{$1}", "spec/requests/#{$1}_controller", "spec/controllers/#{$1}_controller"]
      when %r{\Aapp/views/(.+)\.[^/]+\z}
        ["spec/requests/#{File.dirname($1)}"]
      when %r{\Aapp/components/(.+?)\.(?:[^/]+\.)?(?:erb|haml|slim)\z}
        ["spec/components/#{$1}"]
      when %r{\Aapp/(.+)\.rb\z}
        ["spec/#{$1}"]
      when %r{\Alib/(.+)\.rb\z}
        ["spec/lib/#{$1}", "spec/#{$1}"]
      else
        []
      end
    end
  end
end
