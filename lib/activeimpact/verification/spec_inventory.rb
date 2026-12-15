# frozen_string_literal: true

require_relative "../verification"

module ActiveImpact
  class Verification::SpecInventory
    EXCLUDED = %w[spec/support/ spec/factories/ spec/fixtures/].freeze
    private_constant :EXCLUDED

    attr_reader :specs

    def initialize(root)
      @root = File.realpath(root)
      @paths = ProjectFiles.glob(@root, "spec", "**/*_spec.rb", exclude: EXCLUDED)
      @specs = @paths.to_set
      @by_directory = group_by_directory
    end

    def source_path?(path)
      !spec_stems(path).empty?
    end

    def exclusion(path)
      return "support, factory and fixture files are excluded" if path.start_with?(*EXCLUDED)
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
      path.start_with?("spec/") && path.end_with?("_spec.rb")
    end

    def group_by_directory
      groups = Hash.new { |hash, dir| hash[dir] = [] }
      @paths.each do |spec|
        dir = File.dirname(spec)
        until dir == "spec"
          groups[dir] << spec
          dir = File.dirname(dir)
        end
      end
      groups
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
