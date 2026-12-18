# frozen_string_literal: true

require "shellwords"
require_relative "../project_layout"
require_relative "../verification"

module ActiveImpact
  class Verification::Scope
    HELPERS = %w[spec/spec_helper.rb spec/rails_helper.rb spec_helper.rb rails_helper.rb].freeze
    private_constant :HELPERS

    def initialize(root:, paths:, previous_paths: paths, previous_options: nil, layout: nil, targets: [])
      @root = File.realpath(root)
      @layout = layout || ProjectLayout.new(@root)
      @paths = paths.to_set
      @previous_paths = previous_paths.to_set
      @limitations = []
      current = require_values(current_options)
      initialize_required_files(current, previous_options)
      @shared_changes = @paths.sort.filter_map { |path| shared_change(path) }
      independent_roots(paths + targets)
      @layout.omissions.each { |message| @limitations << message }
      unassessed_paths = paths.select { |path| @layout.unsupported_executable?(path) }
      @limitations << "unsupported executable inputs need independent scope review: #{unassessed_paths.sort.join(", ")}" if unassessed_paths.any?
    end

    def coverage_environment(root, targets, enabled:)
      return {} unless enabled
      owners = targets.map { |path| @layout.owner(path) }.uniq
      categories = targets.map { |path| @layout.local_path(path).split("/")[1] }.uniq
      coverage_variables(root, owners, categories)
    end

    def to_h
      reasons = @shared_changes.reject { |item| item[:certainty] == "potential" }.map { |item| item[:reason] }
      {changes: @shared_changes, limitations: @limitations.uniq,
       recommend_full_suite: reasons.any?, reasons: reasons.uniq}
    end

    private

    def initialize_required_files(current, previous_options)
      before = if previous_options
        require_values(previous_options)
      elsif !@paths.include?(".rspec") && @previous_paths.any?
        current
      else
        []
      end
      @required = required_files(current)
      @previously_required = required_files(before, baseline: true)
    end

    def coverage_variables(root, owners, categories)
      env = {"COVERAGE" => "1", "COVERAGE_SNIPPETS" => "1"}
      prefix = (owners.one? && owners.first != ".") ? owners.first : nil
      scope = coverage_scope(prefix, owners, categories)
      env["COVERAGE_ONLY"] = File.join(root, scope, "**/*") if scope
      env
    end

    def coverage_scope(prefix, owners, categories)
      return "**/app" if owners.size > 1
      category = categories.first
      base = [prefix, "app"].compact.join("/")
      return "#{base}/#{category}" if categories.one? && %w[models components interactions services].include?(category)
      base if File.directory?(File.join(@root, base))
    end

    def shared_change(path)
      local = @layout.local_path(path)
      return item(path, "rspec_options", "global", "changes RSpec's options for every invocation.") if local == ".rspec"
      return item(path, "dependency_environment", "global", "changes the bundle used to load and run specs.") if %w[Gemfile Gemfile.lock].include?(local) || local.end_with?(".gemspec")
      return item(path, "rspec_require", "global", require_reason(path)) if @required.key?(path) || @previously_required.key?(path)
      return item(path, "rspec_helper", "conventional", "a conventional RSpec helper changed; .rspec does not prove it is loaded globally.") if HELPERS.include?(local)
      return item(path, "spec_factory", "conventional", "a changed Ruby factory may affect other specs.") if local.start_with?("spec/factories/") && local.end_with?(".rb")
      return item(path, "rails_boot", "global", "changes Rails boot, application, routes, test environment or initializer setup.") if rails_boot?(path)
      item(path, "spec_support", "potential", "a support file may be shared; global loading was not established.") if local.start_with?("spec/support/")
    end

    def require_reason(path)
      return "the baseline .rspec loaded this project file; review the new setup." unless @required.key?(path)
      return "the current .rspec explicitly loads this project file." if @required[path]
      "the current .rspec still requires this missing or unsafe project file; resolve the setup before running RSpec."
    end

    def item(path, kind, certainty, reason)
      {path: path, kind: kind, certainty: certainty, reason: reason}
    end

    def rails_boot?(path)
      local = @layout.local_path(path)
      %w[config/boot.rb config/application.rb config/environment.rb config/routes.rb config/environments/test.rb].include?(local) ||
        local.start_with?("config/initializers/")
    end

    def independent_roots(paths)
      roots = @layout.independent_roots(paths)
      return if roots.empty?
      @limitations << "independent project roots require their own verified bundle and setup: #{roots.sort.join(", ")}"
      roots.each { |root| @shared_changes << item(root, "independent_context", "global", "this root has an independent bundle or gemspec.") }
    end

    def current_options
      file = File.join(@root, ".rspec")
      return unless File.exist?(file) || File.symlink?(file)
      return File.read(file) if ProjectFiles.file?(@root, ".rspec")
      limitation(".rspec resolves outside the project or is not a regular file; local require detection is incomplete.")
    rescue SystemCallError
      limitation(".rspec could not be read; local require detection is incomplete.")
    end

    def required_files(values, baseline: false)
      values.each_with_object({}) do |value, files|
        next unless (path = resolve_local_require(value, baseline: baseline))
        files[path] = local_file?(path)
      end
    end

    def require_values(source)
      return [] unless source
      if source.include?("<%")
        limitation(".rspec uses ERB; local require detection is incomplete.")
        return []
      end
      tokens = source.each_line.reject { |line| line.lstrip.start_with?("#") }.flat_map { |line| Shellwords.split(line) }
      if tokens.any? { |token| token.start_with?("-I", "--default-path") }
        limitation(".rspec custom load paths are outside local require detection.")
      end
      tokens.each_with_index.filter_map { |token, index| require_value(token, tokens[index + 1]) }
    rescue ArgumentError, EncodingError
      limitation(".rspec could not be parsed; local require detection is incomplete.")
      []
    end

    def require_value(token, following)
      value = case token
      when "--require", "-r" then following
      when /\A--require=/ then token.delete_prefix("--require=")
      when /\A-r./ then token.delete_prefix("-r")
      else return
      end
      return value if value && !value.empty? && !value.start_with?("-")
      limitation(".rspec has a --require option without a literal value.")
    end

    def resolve_local_require(value, baseline:)
      if unsafe_require?(value)
        return limitation(".rspec has a dynamic or unsafe --require value; local require detection is incomplete.")
      end
      candidates = require_candidates(value)
      found = candidates.select { |path| (baseline && @paths.include?(path)) ? @previous_paths.include?(path) : local_file?(path) }
      found = candidates.select { |path| @previous_paths.include?(path) } if found.empty? && !baseline
      return found.first if found.one?
      return limitation(".rspec has an ambiguous project --require; local require detection is incomplete.") if found.any?
      limitation(".rspec local --require could not be resolved inside the project.") if value.start_with?("./")
    end

    def unsafe_require?(value)
      parts = value.delete_prefix("./").split("/", -1)
      value.start_with?("~") || value.match?(/[\0\r\n$`*?{}()|;&<>\\]/) ||
        (parts & ["", ".", ".."]).any?
    end

    def require_candidates(value)
      name = "#{value.delete_prefix("./").delete_suffix(".rb")}.rb"
      return [name] if value.start_with?("./")
      ["lib/#{name}", "spec/#{name}"]
    end

    def local_file?(path)
      ProjectFiles.file?(@root, path)
    end

    def limitation(message)
      @limitations << message
      nil
    end
  end
end
