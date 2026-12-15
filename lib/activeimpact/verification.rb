# frozen_string_literal: true

require_relative "project_files"
require_relative "project_layout"

module ActiveImpact
  class Verification
    require_relative "verification/worktree_fingerprint"
    require_relative "verification/state_store"
    require_relative "verification/receipt"
    require_relative "verification/evidence"
    require_relative "verification/rspec_execution_evidence"

    def initialize(changes, plan, quality: nil, prepare: nil, coverage: false, impact: false, fingerprint_policy: nil,
      size_outcome: {status: "passed"}, recommendation: {action: "unknown", reason_codes: []}, receipt: nil, scope: nil)
      @changes = changes
      @plan = plan
      @quality = quality
      @prepare = prepare
      @coverage = coverage
      @size_outcome = size_outcome
      @recommendation = recommendation
      @receipt = receipt
      @scope = scope
      @fingerprint = WorktreeFingerprint.new(changes, targets: plan.targets,
        options: {coverage: coverage, impact: impact}, policy: fingerprint_policy,
        hooks: {quality: quality, prepare: prepare})
      @state_store = StateStore.new(@fingerprint.project_id, @fingerprint.worktree_id, root: changes.root) if
        @fingerprint.project_id
      @steps = %i[quality preparation rspec].to_h { |step| [step, step_result("skipped")] }
    end

    def run
      start = @fingerprint.capture
      save_state(status: "running", start: start.to_h)
      handle_run
      finish_run(start)
      raise @run_error if @run_error && !@receipt
      warn @run_error.message if @run_error
      status = exit_status
      exit(status) unless status.zero?
    end

    private

    def run_suite
      targets = @plan.targets.dup
      if targets.any? && layout.independent_roots(targets).any?
        @independent = true
        return warn "Verification skipped. Run each independent suite from its own root with its verified bundle and setup."
      end
      env = {"ACTIVEIMPACT_BASE" => @changes.base}
      return if @quality && !run_step(:quality, @quality, env: env)
      if targets.empty?
        puts "No spec targets found. RSpec skipped."
        return
      end
      if @prepare && targets.any? { |path| layout.local_path(path).start_with?("spec/system/") }
        return unless run_step(:preparation, @prepare, env: env.merge("RAILS_ENV" => "test"))
      end
      run_rspec(targets)
    end

    def run_rspec(targets)
      root = File.realpath(@changes.root)
      invalid = targets.reject do |path|
        eligible = @plan.respond_to?(:inventory) ? @plan.inventory.eligible?(path) : path.start_with?("spec/") && path.end_with?("_spec.rb")
        eligible && File.expand_path(path, root) == File.join(root, path) && ProjectFiles.file?(root, path)
      end
      raise ArgumentError, "RSpec targets no longer point to regular project spec files: #{invalid.join(", ")}" if invalid.any?
      raise ArgumentError, "ActiveImpact bounds this RSpec invocation to #{Verification::RSpecExecutionEvidence.max_targets} selected specs or #{Verification::RSpecExecutionEvidence.max_argument_bytes} path bytes; reduce scope or use full-suite trusted host evidence." if Verification::RSpecExecutionEvidence.limit_reason(targets)
      capture = Verification::RSpecExecutionEvidence.new(root: root, targets: targets) if @receipt
      environment = coverage_environment(root, targets).merge(capture&.environment || {})
      files = targets.map { |path| path.start_with?("-") ? "./#{path}" : path }
      run_step(:rspec, "bundle", "exec", "rspec", *capture&.arguments, *files, env: environment)
    ensure
      @execution_proof = capture.read if capture
    end

    def handle_run
      return warn @size_outcome[:error] if @size_outcome.fetch(:status) == "failed"
      run_suite
    rescue Interrupt
      @interrupted = true
      @steps[@current_step] = step_result("interrupted", signal: 2) if @current_step
    rescue => error
      @run_error = error
    end

    def finish_run(start)
      finish = @fingerprint.capture
      @freshness = freshness(start, finish)
      save_state(status: @freshness, start: start.to_h, finish: finish.to_h)
      return unless @receipt
      write_receipt(start, finish)
      return unless @steps[:rspec][:status] == "passed" && ReceiptEvidence.execution_status(@execution_proof) != :passed
      warn "RSpec exited successfully, but selected verification remains unconfirmed. Rerun without filters or --dry-run " \
        "using a new receipt, or check this receipt with activeimpact evidence."
    end

    def run_step(step, program, *args, env:)
      @current_step = step
      @steps[step] = execute(program, *args, env: env)
      @current_step = nil
      @steps[step][:status] == "passed"
    end

    def step_result(status, exit_status: nil, signal: nil)
      {status: status, exit_status: exit_status, signal: signal}
    end

    def exit_status
      return 130 if @interrupted
      return 128 + interrupted_step[:signal] if interrupted_step
      failure = @steps.values.find { |step| step[:status] == "failed" }
      return failure[:exit_status] || 1 if failure
      return 1 if @size_outcome.fetch(:status) == "failed" || @run_error || @receipt_write_failed
      return 2 if @independent
      return 1 if (@receipt || @fingerprint.project_id) && @steps[:rspec][:status] != "skipped" &&
        %w[stale unknown].include?(@freshness)
      0
    end

    def interrupted_step
      @steps.values.find { |step| step[:status] == "interrupted" }
    end

    def overall_result
      return "interrupted" if @interrupted || interrupted_step
      return "failed" if @size_outcome.fetch(:status) == "failed" || @run_error || @steps.values.any? { |step| step[:status] == "failed" }
      return @freshness if %w[stale unknown].include?(@freshness)
      (@steps[:rspec][:status] == "skipped") ? "skipped" : "passed"
    end

    def write_receipt(start, finish)
      @receipt.write(@receipt.payload(start: start, finish: finish, freshness: @freshness,
        plan: @plan, size: @size_outcome, recommendation: @recommendation,
        steps: @steps, result: overall_result, execution: @execution_proof))
    rescue
      @receipt_write_failed = true
      warn "Could not write ActiveImpact receipt."
    end

    def freshness(start, finish)
      return "unknown" unless start.complete && finish.complete
      (start.identity_digest == finish.identity_digest) ? "current" : "stale"
    end

    def save_state(state)
      return if !@state_store || @state_store.write(state)
      warn "Could not record ActiveImpact verification freshness state."
    rescue
      warn "Could not record ActiveImpact verification freshness state."
    end

    def layout
      @layout ||= @plan.respond_to?(:layout) ? @plan.layout : ProjectLayout.new(@changes.root)
    end

    def coverage_environment(root, targets)
      return {} unless @coverage
      require_relative "verification/scope"
      scope = @scope || Verification::Scope.new(root: root, paths: @changes.paths, layout: layout, targets: targets)
      scope.coverage_environment(root, targets, enabled: true)
    end

    def execute(program, *args, env: {})
      $stdout.flush
      ok = system(env, [program, program], *args, chdir: @changes.root)
      process = $?
      return step_result("passed", exit_status: 0) if ok
      warn "Failed to run #{program}"
      return step_result("interrupted", signal: process.termsig) if process&.signaled?
      step_result("failed", exit_status: process&.exitstatus || 1)
    end
  end
end
