# frozen_string_literal: true

require_relative "../verification"
require_relative "../project_layout"

module ActiveImpact
  class Verification::SpecInventory
    EXCLUDED = %w[spec/support/ spec/factories/ spec/fixtures/].freeze
    private_constant :EXCLUDED

    attr_reader :specs

    def initialize(root, layout: nil)
      @root = File.realpath(root)
      @layout = layout || ProjectLayout.new(@root)
      @paths = @layout.roots.flat_map { |project| spec_paths(project) }.uniq.sort
      @specs = @paths.to_set
      @by_directory = group_by_directory
    end

    def source_path?(path)
      @layout.source?(path) || !spec_stems(path).empty?
    end

    def eligible?(path)
      specs.include?(path) && @layout.spec?(path) && ProjectFiles.file?(@root, path)
    end

    def exclusion(path)
      local = @layout.local_path(path)
      return "support, factory and fixture files are excluded" if local.start_with?(*EXCLUDED)
      return "symlinked path is excluded" if ProjectFiles.symlink?(@root, path)
      return "spec file is not present in the current checkout" if spec_path?(path) && !@specs.include?(path)
      file = File.join(@root, path)
      "non-regular path is excluded" if File.exist?(file) && !File.file?(file) && source_path?(path)
    end

    def select(path, fallback: true)
      return [[path], :direct_spec, nil] if @specs.include?(path)
      stems = spec_stems(path)
      return unless stems.any? || spec_path?(path)
      exact = stems.map { |stem| "#{stem}_spec.rb" }.select { |spec| @specs.include?(spec) }
      return [exact, :exact, nil] if exact.any? || !fallback
      fallback_specs(stems, path)
    end

    private

    def spec_path?(path)
      @layout.spec?(path)
    end

    def spec_paths(project)
      prefix = (project == ".") ? "spec" : "#{project}/spec"
      excluded = EXCLUDED.map { |path| "#{prefix}/#{path.delete_prefix("spec/")}" }
      ProjectFiles.glob(@root, prefix, "**/*_spec.rb", exclude: excluded, project_root: project)
    end

    def group_by_directory
      groups = Hash.new { |hash, dir| hash[dir] = [] }
      @paths.each do |spec|
        owner = @layout.owner(spec)
        local = @layout.local_path(spec)
        raise ArgumentError, "Spec inventory contains a path outside the owner spec root" unless valid_local_spec_path?(local)
        dir = File.dirname(local)
        while dir.start_with?("spec/")
          groups[(owner == ".") ? dir : "#{owner}/#{dir}"] << spec
          dir = File.dirname(dir)
        end
      end
      groups
    end

    def valid_local_spec_path?(path)
      path.is_a?(String) && path.start_with?("spec/") && path.end_with?("_spec.rb") &&
        path.split("/").none? { |part| part.empty? || %w[. ..].include?(part) }
    end

    def fallback_specs(stems, path)
      directories = stems + stems.map { |stem| File.dirname(stem) }
      directories << stems.first.split("/").first(2).join("/") if path.start_with?("app/")
      directories.uniq.each do |dir|
        next if dir == "spec"
        return [@by_directory[dir], :fallback, dir] if @by_directory.key?(dir)
        file = "#{dir}_spec.rb"
        return [[file], :fallback, file] if @specs.include?(file)
      end
      [[], nil, nil]
    end

    def spec_stems(path)
      owner = @layout.owner(path)
      local = @layout.local_path(path)
      local_spec_stems(local).map { |stem| (owner == ".") ? stem : "#{owner}/#{stem}" }
    end

    def local_spec_stems(local)
      case local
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
