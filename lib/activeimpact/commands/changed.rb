# frozen_string_literal: true

require "json"
require "optparse"

module ActiveImpact
  module Commands
    class Changed
      def run(command, args)
        options = parse(command, args)
        require_relative "../changes"
        changes = Changes.new(base: options[:base])
        size = check_size(command, changes, options)
        return if command == "check-size"
        raise ArgumentError, size[:error] if size&.dig(:status) == "failed" && !%w[verify evidence].include?(command)
        load_plan_support(options)
        impact = options[:impact] ? ::ActiveImpact::Audit.impact(changes) : {}
        plan = build_plan(changes, impact)
        scope = verification_scope(changes)
        return run_evidence(changes, plan, options, size, scope) if command == "evidence"
        print_plan(changes, plan, options, impact, scope) unless size&.dig(:status) == "failed"
        run_verification(changes, plan, options, size, scope) if command == "verify"
      end

      private

      def build_plan(changes, impact)
        Verification::SpecPlan.new(root: changes.root, paths: changes.paths,
          affected: impact.fetch(:affected, []), predecessors: impact.fetch(:predecessors, {}))
      end

      def verification_scope(changes)
        Verification::Scope.new(root: changes.root, paths: changes.paths,
          previous_paths: changes.previous_paths, previous_options: changes.previous_rspec_options)
      end

      def run_verification(changes, plan, options, size, scope)
        Verification.new(changes, plan, **options[:hooks], impact: options[:impact],
          fingerprint_policy: size.except(:error), size_outcome: size,
          recommendation: plan.recommendation(scope.to_h),
          receipt: options[:receipt] && Verification::Receipt.new(options[:receipt], root: changes.root)).run_for_cli
      end

      def run_evidence(changes, plan, options, size, scope)
        require_relative "../verification/evidence"
        require_relative "../presentation/evidence"
        assessment = Verification::Evidence.new(changes: changes, plan: plan, scope: scope,
          size: size.except(:error), fingerprint_policy: size.except(:error), impact: options[:impact],
          receipt_path: options[:receipt], hooks: options[:hooks].except(:coverage),
          coverage: options[:hooks].fetch(:coverage, false))
        report = assessment.to_h
        puts Presentation::Evidence.new(report).render(json: options[:json])
        assessment.exit_status(report)
      end

      def check_size(command, changes, options)
        return unless %w[check-size verify evidence].include?(command)
        require_relative "../policy"
        require_relative "../size_check"
        policy = Policy.new(changes, path: options[:policy], trusted: options[:trusted_policy])
        limits = policy.effective_limits(options[:limits], trusted: options[:trusted_policy])
        violations = SizeCheck.new(changes, **limits).violations
        result = size_result(policy, options, limits)
        return passing_size(command, changes, result) if violations.empty?
        failing_size(command, options, violations, result)
      end

      def size_result(policy, options, limits)
        {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
         source: options[:trusted_policy] ? "trusted_base" : "worktree", limits: limits,
         uncertain_references: policy.uncertain_references}
      end

      def passing_size(command, changes, result)
        puts "Ruby size check passed against #{changes.base}" unless command == "evidence"
        result.merge(status: "passed")
      end

      def failing_size(command, options, violations, result)
        error = violations.join("\n")
        return result.merge(status: "failed", error: error) if command == "evidence" || command == "verify" && options[:receipt]
        raise ArgumentError, error
      end

      def load_plan_support(options)
        require_relative "../verification/spec_plan"
        require_relative "../verification/scope"
        require_relative "../presentation/plan_formatter"
        require_relative "../audit" if options[:impact]
      end

      def parse(command, args)
        options = {base: ENV["ACTIVEIMPACT_BASE"], limits: {}, hooks: {}, impact: command == "impact"}
        parser = option_parser(command, options)
        parser.parse!(args)
        validate_options(command, args, options, parser)
        Presentation::Summary.validate(options) if options[:summary]
        options
      end

      def option_parser(command, options)
        OptionParser.new do |opts|
          opts.banner = "Usage: activeimpact #{command} [options]"
          opts.on("--base REF", "Compare with the merge base of REF and HEAD") { |ref| options[:base] = ref }
          size_options(opts, options[:limits], options) if %w[check-size verify evidence].include?(command)
          hook_options(opts, options[:hooks], command) if %w[verify evidence].include?(command)
          receipt_option(opts, command, options)
          opts.on("--impact", "Include callers and their specs") { options[:impact] = true } if %w[verify evidence].include?(command)
          opts.on("--explain", "Explain selection reasons and one caller path") { options[:explain] = true } if %w[impact verify].include?(command)
          output_options(opts, options, command) if %w[plan impact verify evidence].include?(command)
        end
      end

      def receipt_option(opts, command, options)
        return unless %w[verify evidence].include?(command)
        description = (command == "verify") ? "Write verification results to a new local JSON file" : "Read existing verification evidence"
        opts.on("--receipt PATH", description) { |path| options[:receipt] = path }
      end

      def output_options(opts, options, command)
        opts.on("--verbose", "List all paths and warning diagnostics") { options[:verbose] = true } unless command == "evidence"
        opts.on("--json", "Print structured evidence as JSON") { options[:json] = true } if command == "evidence"
        opts.on("--format FORMAT", %w[text markdown], "Select human output format") { |format| options[:format] = format } if command == "impact"
        return unless %w[plan impact].include?(command)
        require_relative "../presentation/summary"
        Presentation::Summary.options(opts, options, "Print the plan as JSON")
      end

      def validate_options(command, args, options, parser)
        raise ArgumentError, parser.to_s unless args.empty?
        raise ArgumentError, "Limits must be positive" unless options[:limits].values.all?(&:positive?)
        raise ArgumentError, "--trusted-policy requires --base REF or ACTIVEIMPACT_BASE" if options[:trusted_policy] && options[:base].nil?
        raise ArgumentError, "--format and --json cannot be combined" if options[:format] && options[:json]
        raise ArgumentError, "--explain for verify requires --impact" if command == "verify" && options[:explain] && !options[:impact]
      end

      def size_options(opts, limits, options)
        opts.on("--method-limit N", Integer, "Maximum method body lines (15)") { |n| limits[:method_limit] = n }
        opts.on("--type-limit N", Integer, "Maximum class or module body lines (150)") { |n| limits[:type_limit] = n }
        opts.on("--policy PATH", "Select a repository-relative YAML policy file") { |path| options[:policy] = path }
        opts.on("--trusted-policy", "Read the selected policy from an explicit base") { options[:trusted_policy] = true }
      end

      def hook_options(opts, hooks, command)
        comparison = command == "evidence"
        quality = comparison ? "Match receipt quality hook; do not run it" : "Executable to run before RSpec"
        prepare = comparison ? "Match receipt preparation hook; do not run it" : "Executable to run before system specs"
        coverage = comparison ? "Match receipt coverage setting; do not run tools" : "Set coverage variables for RSpec"
        opts.on("--quality PATH", quality) { |path| hooks[:quality] = path }
        opts.on("--prepare PATH", prepare) { |path| hooks[:prepare] = path }
        opts.on("--coverage", coverage) { hooks[:coverage] = true }
      end

      def print_plan(changes, plan, options, impact, scope)
        formatter = Presentation::PlanFormatter.new(changes: changes, plan: plan, impact: impact,
          verification_scope: scope, format: options[:format] || "text", json: options[:json],
          verbose: options[:verbose], explain: options[:explain], summary: options[:summary])
        puts formatter.render
      end
    end
  end
end
