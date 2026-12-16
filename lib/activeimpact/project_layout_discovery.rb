# frozen_string_literal: true

require "yaml"
require_relative "project_files"
require_relative "policy"

module ActiveImpact
  class ProjectLayoutDiscovery
    CONTAINERS = %w[components engines packages packs].freeze
    ROOT_MARKERS = %w[app lib spec test config db].freeze
    IGNORED = %w[.git vendor tmp log coverage cache node_modules dist build .bundle fixtures].freeze
    MAX_ROOTS = 128
    MAX_PATHS = 50_000
    MAX_DEPTH = 5

    attr_reader :roots, :omissions, :paths

    def initialize(root, paths: nil, current_paths: nil, configured_roots: [], changed_paths: [])
      @root = File.realpath(root)
      @omissions = []
      current = paths || filesystem_paths
      @paths = bounded_paths(current + changed_paths)
      @current_paths = Set.new(current_paths || current)
      discovered = discover_roots(@paths)
      @roots = (discovered + configured_roots).uniq.sort
      reject_expansion!
      report_missing_roots
      validate_manifests
    end

    private

    def filesystem_paths
      paths = []
      pending = [["", 0]]
      @visited_paths = 0
      until pending.empty? || @visited_paths >= MAX_PATHS
        parent, depth = pending.pop
        scan_children(parent, depth, paths, pending)
      end
      @omissions << "layout discovery stopped at #{MAX_PATHS} paths" if @visited_paths >= MAX_PATHS
      paths
    rescue SystemCallError
      @omissions << "some project paths could not be inspected during layout discovery"
      paths
    end

    def scan_children(parent, depth, paths, pending)
      Dir.each_child(File.join(@root, parent)) do |name|
        next if ignored?(name)
        break if @visited_paths >= MAX_PATHS
        path = parent.empty? ? name : File.join(parent, name)
        @visited_paths += 1
        stat = File.lstat(File.join(@root, path))
        pending << [path, depth + 1] if stat.directory? && depth < MAX_DEPTH
        paths << path if stat.file?
      end
    rescue SystemCallError
      @omissions << "project directory #{parent.empty? ? "." : parent} could not be inspected"
    end

    def bounded_paths(paths)
      paths = paths.uniq.sort_by(&:b)
      return paths if paths.size <= MAX_PATHS
      @omissions << "layout discovery received more than #{MAX_PATHS} paths"
      paths.first(MAX_PATHS)
    end

    def discover_roots(paths)
      candidates = package_candidates(paths) + nested_app_candidates(paths)
      recognized = candidates.uniq.select { |path| recognized_root?(path, paths) }
      report_unrecognized_roots(candidates.uniq - recognized, paths)
      recognized
    end

    def package_candidates(paths)
      paths.filter_map do |path|
        parts = path.split("/")
        root = parts.first(2).join("/")
        root if CONTAINERS.include?(parts.first) &&
          (parts.size > 2 || File.symlink?(File.join(@root, root)))
      end
    end

    def nested_app_candidates(paths)
      paths.filter_map do |path|
        parts = path.split("/")
        next unless parts.size.between?(3, MAX_DEPTH + 1)
        marker = %w[Gemfile].include?(parts.last) || parts.last.end_with?(".gemspec") ||
          (parts.last == "application.rb" && parts[-2] == "config")
        next unless marker
        nested_root(parts)
      end
    end

    def nested_root(parts)
      marker_size = (parts.last == "application.rb") ? 2 : 1
      parts.first(parts.size - marker_size).join("/")
    end

    def recognized_root?(root, paths)
      local = paths.filter_map { |path| path.delete_prefix("#{root}/") if path.start_with?("#{root}/") }
      return false if local.empty? || ignored_root?(root)
      container = CONTAINERS.include?(root.split("/").first)
      markers = local.any? { |path| ROOT_MARKERS.any? { |marker| path.start_with?("#{marker}/") } }
      return container && (local.include?("package.yml") || markers) if container
      local.include?("Gemfile") && local.include?("config/application.rb") &&
        local.any? { |path| path.start_with?("app/") }
    end

    def ignored_root?(path)
      path.split("/").any? { |part| ignored?(part) }
    end

    def ignored?(name)
      name.start_with?(".") || IGNORED.include?(name)
    end

    def reject_expansion!
      raise ArgumentError, "project layout exceeds #{MAX_ROOTS} roots" if roots.size >= MAX_ROOTS
    end

    def report_missing_roots
      roots.each do |root|
        next if directory?(File.join(@root, root)) && current_markers?(root)
        @omissions << "recognized project root #{root} has no supported sources or specs in the current checkout"
      end
    end

    def current_markers?(root)
      @current_paths.any? do |path|
        next false unless path.start_with?("#{root}/") && ProjectFiles.file?(@root, path)
        local = path.delete_prefix("#{root}/")
        ROOT_MARKERS.any? { |marker| local.start_with?("#{marker}/") }
      end
    end

    def report_unrecognized_roots(roots, paths)
      roots.each do |root|
        next unless executable_candidate?(root, paths)
        @omissions << "unrecognized project root #{root} contains Ruby code; add a validated project_roots entry or use app, lib, spec, test, config or db"
      end
    end

    def executable_candidate?(root, paths)
      paths.any? do |path|
        path.start_with?("#{root}/") && (path.end_with?(".rb") || path.start_with?("#{root}/bin/", "#{root}/exe/"))
      end
    end

    def validate_manifests
      roots.select { |root| CONTAINERS.include?(root.split("/").first) }.each do |root|
        path = File.join(root, "package.yml")
        next unless paths.include?(path) || File.exist?(File.join(@root, path)) || File.symlink?(File.join(@root, path))
        validate_manifest(path)
      end
    end

    def validate_manifest(path)
      return @omissions << "package manifest at #{path} is not a regular project file" unless ProjectFiles.file?(@root, path)
      source = File.binread(File.join(@root, path), 16_385)
      utf8 = source.dup.force_encoding(Encoding::UTF_8)
      raise ArgumentError if source.bytesize > 16_384 || !utf8.valid_encoding?
      Policy.safe_yaml_document(utf8)
    rescue ArgumentError, EncodingError, Psych::Exception, SystemCallError
      @omissions << "package manifest at #{path} is not bounded safe YAML"
    end

    def directory?(path)
      File.lstat(path).directory?
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES
      false
    end
  end
end
