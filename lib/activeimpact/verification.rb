# frozen_string_literal: true

require_relative "project_files"

module ActiveImpact
  class Verification
    def initialize(changes, plan, quality: nil, prepare: nil, coverage: false)
      @changes = changes
      @plan = plan
      @quality = quality
      @prepare = prepare
      @coverage = coverage
    end

    def run
      targets = @plan.targets.dup
      env = {"ACTIVEIMPACT_BASE" => @changes.base}
      execute(@quality, env: env) if @quality
      if targets.empty?
        puts "No spec targets found. RSpec skipped."
        return
      end
      if @prepare && targets.any? { |path| path.start_with?("spec/system/") }
        execute(@prepare, env: env.merge("RAILS_ENV" => "test"))
      end
      root = File.realpath(@changes.root)
      invalid = targets.reject { |path| safe_target?(root, path) }
      raise ArgumentError, "RSpec targets no longer point to regular project spec files: #{invalid.join(", ")}" if invalid.any?
      execute("bundle", "exec", "rspec", *targets, env: coverage_environment(root, targets))
    end

    private

    def safe_target?(root, path)
      path.start_with?("spec/") && path.end_with?("_spec.rb") &&
        File.expand_path(path, root) == File.join(root, path) &&
        ProjectFiles.file?(root, path)
    end

    def coverage_environment(root, targets)
      return {} unless @coverage
      env = {"COVERAGE" => "1", "COVERAGE_SNIPPETS" => "1"}
      categories = targets.map { |path| path.split("/")[1] }.uniq
      category = categories.first
      scope = if categories.one? && %w[models components interactions services].include?(category)
        "app/#{category}"
      elsif File.directory?(File.join(root, "app"))
        "app"
      end
      env["COVERAGE_ONLY"] = File.join(root, scope, "**/*") if scope
      env
    end

    def execute(program, *args, env: {})
      $stdout.flush
      ok = system(env, [program, program], *args, chdir: @changes.root)
      return if ok
      warn "Failed to run #{program}"
      exit($?.exitstatus || 1)
    end
  end
end
