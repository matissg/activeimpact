# frozen_string_literal: true

require_relative "project_layout_discovery"

module ActiveImpact
  class ProjectLayout
    CODE_ROOTS = %w[app lib config db bin exe].freeze
    SPEC_ROOTS = %w[spec test].freeze
    private_constant :CODE_ROOTS, :SPEC_ROOTS
    attr_reader :roots, :omissions

    def initialize(root, paths: nil, current_paths: nil, configured_roots: [], changed_paths: [])
      @root = File.realpath(root)
      discovery = ProjectLayoutDiscovery.new(@root, paths: paths, current_paths: current_paths,
        configured_roots: configured_roots, changed_paths: changed_paths)
      @roots = (["."] + discovery.roots).uniq.sort_by { |path| [-path.count("/"), path] }
      @omissions = discovery.omissions
      @paths = discovery.paths
    end

    def owner(path)
      roots.find { |candidate| path == candidate || path.start_with?("#{candidate}/") } || "."
    end

    def local_path(path)
      root = owner(path)
      (root == ".") ? path : path.delete_prefix("#{root}/")
    end

    def independent_roots(paths)
      paths.map { |path| owner(path) }.uniq.select { |root| independent?(root) }
    end

    def independent?(root)
      return false if root == "."
      ProjectFiles.file?(@root, File.join(root, "Gemfile")) ||
        @paths.any? { |path| File.dirname(path) == root && path.end_with?(".gemspec") }
    end

    def verification_input?(path)
      local = local_path(path)
      ProjectFiles.verification_input?(local) || local == "package.yml" || local.end_with?(".gemspec")
    end

    def code_roots
      roots_with_prefixes(CODE_ROOTS)
    end

    def spec_roots
      roots_with_prefixes(SPEC_ROOTS)
    end

    def to_h
      {project_roots: roots.sort, code_roots: code_roots, spec_roots: spec_roots, omissions: omissions}
    end

    def source?(path)
      local = local_path(path)
      local.end_with?(".rb") && local.start_with?("app/", "lib/") &&
        !local.start_with?("app/assets/", "app/javascript/")
    end

    def spec?(path)
      local = local_path(path)
      local.start_with?("spec/") && local.end_with?("_spec.rb") && !excluded_spec?(local)
    end

    def unsupported_executable?(path)
      return false if ignored_path?(path) || source?(path) || spec?(path)
      local = local_path(path)
      return false if local.start_with?("spec/")
      return true if local.end_with?(".rb") || local.start_with?("bin/", "exe/")
      File.lstat(File.join(@root, path)).mode & 0o111 != 0
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::ELOOP, Errno::EACCES
      false
    end

    private

    def roots_with_prefixes(prefixes)
      @paths.filter_map do |path|
        root = owner(path)
        local = local_path(path)
        prefix = prefixes.find { |candidate| local.start_with?("#{candidate}/") }
        next unless prefix
        (root == ".") ? prefix : File.join(root, prefix)
      end.uniq.sort
    end

    def excluded_spec?(path)
      path.start_with?("spec/support/", "spec/factories/", "spec/fixtures/")
    end

    def ignored_path?(path)
      path.split("/").any? { |part| part.start_with?(".") || ProjectLayoutDiscovery::IGNORED.include?(part) }
    end
  end
end
