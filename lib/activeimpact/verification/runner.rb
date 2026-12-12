# frozen_string_literal: true

module ActiveImpact
  class Verification
    # Keep the original constructor identity while exposing its verification role.
    # standard:disable Naming/ConstantName
    Runner = self
    # standard:enable Naming/ConstantName

    def initialize(changes, plan, quality: nil, prepare: nil, coverage: false)
      @changes = changes
      @plan = plan
      @quality = quality
      @prepare = prepare
      @coverage = coverage
    end

    def run
      env = {"ACTIVEIMPACT_BASE" => @changes.base}
      execute(@quality, env: env) if @quality
      if @plan.targets.empty?
        puts "No spec targets found. RSpec skipped."
        return
      end
      if @prepare && @plan.targets.any? { |path| path.start_with?("spec/system/") }
        execute(@prepare, env: env.merge("RAILS_ENV" => "test"))
      end
      execute("bundle", "exec", "rspec", *@plan.targets, env: coverage_environment)
    end

    private

    def coverage_environment
      return {} unless @coverage
      env = {"COVERAGE" => "1", "COVERAGE_SNIPPETS" => "1"}
      categories = @plan.targets.map { |path| path.split("/")[1] }.uniq
      category = categories.first
      scope = if categories.one? && %w[models components interactions services].include?(category)
        "app/#{category}"
      elsif File.directory?(File.join(@changes.root, "app"))
        "app"
      end
      env["COVERAGE_ONLY"] = File.join(@changes.root, scope, "**/*") if scope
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
