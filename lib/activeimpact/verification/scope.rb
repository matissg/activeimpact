# frozen_string_literal: true

require "shellwords"
require_relative "runner"

module ActiveImpact
  class Verification::Scope
    HELPERS = %w[spec/spec_helper.rb spec/rails_helper.rb spec_helper.rb rails_helper.rb].freeze

    def initialize(root:, paths:)
      @root = File.realpath(root)
      @paths = paths.uniq.sort
      @limitations = []
      @required = required_local_files.to_set
      @shared_changes = @paths.filter_map { |path| shared_change(path) }
    end

    def to_h
      reasons = @shared_changes.reject { |item| item[:certainty] == "potential" }.map { |item| item[:reason] }
      {changes: @shared_changes, limitations: @limitations.uniq,
       recommend_full_suite: reasons.any?, reasons: reasons.uniq}
    end

    private

    def shared_change(path)
      return item(path, "rspec_options", "global", "changes RSpec's options for every invocation.") if path == ".rspec"
      return item(path, "dependency_environment", "global", "changes the bundle used to load and run specs.") if %w[Gemfile Gemfile.lock].include?(path) || path.end_with?(".gemspec")
      return item(path, "rspec_require", "global", "the current .rspec file explicitly loads this project file.") if @required.include?(path)
      return item(path, "rspec_helper", "conventional", "a conventional RSpec helper changed; .rspec does not prove it is loaded globally.") if HELPERS.include?(path)
      return item(path, "rails_boot", "global", "changes Rails boot, application, routes, test environment or initializer setup.") if rails_boot?(path)
      item(path, "spec_support", "potential", "a support file may be shared; global loading was not established.") if path.start_with?("spec/support/")
    end

    def item(path, kind, certainty, reason)
      {path: path, kind: kind, certainty: certainty, reason: reason}
    end

    def rails_boot?(path)
      %w[config/boot.rb config/application.rb config/environment.rb config/routes.rb config/environments/test.rb].include?(path) ||
        path.start_with?("config/initializers/")
    end

    def required_local_files
      file = File.join(@root, ".rspec")
      return [] unless File.exist?(file)
      unless File.file?(file)
        limitation(".rspec is not a readable file; local require detection is incomplete.")
        return []
      end
      unless local_file?(".rspec")
        limitation(".rspec resolves outside the project; local require detection is incomplete.")
        return []
      end

      required_files(file)
    rescue ArgumentError, EncodingError, SystemCallError
      limitation(".rspec could not be parsed or read; local require detection is incomplete.")
      []
    end

    def required_files(file)
      lines = File.readlines(file).reject { |line| line.lstrip.start_with?("#") }
      lines.flat_map { |line| require_values(Shellwords.split(line)) }.filter_map { |value| resolve_local_require(value) }
    end

    def require_values(tokens)
      values = []
      tokens.each_with_index do |token, index|
        value = require_value(token, tokens, index)
        values << value if value
      end
      values
    end

    def require_value(token, tokens, index)
      return literal_require(token.delete_prefix("--require=")) if token.start_with?("--require=")
      return literal_require(tokens[index + 1]) if %w[--require -r].include?(token)
      literal_require(token.delete_prefix("-r")) if token.start_with?("-r") && token.length > 2
    end

    def literal_require(value)
      return value unless value.nil? || value.empty? || value.start_with?("-")
      limitation(".rspec has a --require option without a literal value.")
      nil
    end

    def resolve_local_require(value)
      if unsafe_require?(value)
        limitation(".rspec has a dynamic or unsafe --require value; local require detection is incomplete.")
        return
      end
      name = value.delete_prefix("./").delete_suffix(".rb")
      candidates = name.start_with?("spec/") ? [name, "#{name}.rb"] : [name, "#{name}.rb", "spec/#{name}", "spec/#{name}.rb"]
      found = candidates.find { |path| local_file?(path) }
      return found if found
      if expected_local?(value)
        limitation(".rspec local --require could not be resolved inside the project.")
        unresolved_local_file(value, candidates)
      end
    end

    def unresolved_local_file(value, candidates)
      return unless value.start_with?("./", "spec/") || value.end_with?(".rb") ||
        %w[spec_helper rails_helper].include?(value.delete_suffix(".rb"))
      candidates.find { |path| path.start_with?("spec/") && path.end_with?(".rb") }
    end

    def unsafe_require?(value)
      value.start_with?("/") || value.split("/").include?("..") || value.match?(/[\0$*?{}()|;&<>]/)
    end

    def local_file?(path)
      file = File.join(@root, path)
      return false unless File.file?(file)
      real = File.realpath(file)
      real.start_with?("#{@root}/")
    rescue SystemCallError
      false
    end

    def expected_local?(value)
      value.include?("/") || value.start_with?(".") || %w[spec_helper rails_helper].include?(value.delete_suffix(".rb"))
    end

    def limitation(message)
      @limitations << message
      nil
    end
  end
end
