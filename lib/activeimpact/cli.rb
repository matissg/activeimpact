# frozen_string_literal: true

require "optparse"
require "json"

module ActiveImpact
  class CLI
    USAGE = <<~TEXT
      Usage: activeimpact COMMAND [options]
        scan [PATH]       Inventory Ruby files by size
        audit [ROOT]      Report Ruby and Rails references and review evidence
        snapshot [ROOT]   Show and optionally save a compact architecture baseline
        inspect PATH      Explain references around one indexed file
        check-size        Reject new or growing oversized Ruby definitions
        review            Evaluate changed code and return policy findings
        plan              Show changed files and mapped RSpec targets
        impact            Trace changes to callers and related specs
        verify            Check size and run focused verification
        version           Print the gem version

      Run activeimpact COMMAND --help for options.
    TEXT

    def run(args)
      case args
      in ["version" | "--version" | "-v"] then puts VERSION
      in ["--help" | "-h"] | [] then puts USAGE
      in ["scan", *options] then scan(options)
      in ["audit", *options] then audit(options)
      in ["snapshot", *options] then snapshot(options)
      in ["inspect", *options] then run_inspect(options)
      in ["review", *options] then return run_review(options)
      in ["verify" | "check-size" | "plan" | "impact" => command, *options] then result = changed(command, options)
      else raise ArgumentError, USAGE
      end
      result || 0
    rescue ArgumentError, OptionParser::ParseError, SystemCallError => error
      warn error.message
      1
    end

    private

    def audit(args)
      require_relative "commands/audit"
      Commands::Audit.new.run(args)
    end

    def run_inspect(args)
      require_relative "commands/inspect"
      Commands::Inspect.new.run(args)
    end

    def snapshot(args)
      require_relative "commands/snapshot"
      Commands::Snapshot.new.run(args)
    end

    def run_review(args)
      require_relative "commands/review"
      Commands::Review.new.run(args)
    end

    def scan(args)
      return puts "Usage: activeimpact scan [PATH]" if args == ["--help"]
      raise ArgumentError, USAGE if args.size > 1
      rows = ActiveImpact.scan(args.fetch(0, "."))
      puts %w[lines classes modules methods path].join("\t")
      rows.each { |row| puts [row.lines, row.class_count, row.module_count, row.method_count, row.path].join("\t") }
    end

    def changed(command, args)
      options = parse(command, args)
      require_relative "changes"
      changes = Changes.new(base: options[:base])
      evidence = check_size(command, changes, options)
      return if command == "check-size"
      raise ArgumentError, evidence[:error] if evidence&.dig(:status) == "failed" && !options[:receipt]
      load_plan_support(options)
      impact = options[:impact] ? Audit.impact(changes) : {}
      plan = Verification::SpecPlan.new(root: changes.root, paths: changes.paths, affected: impact.fetch(:affected, []),
        predecessors: impact.fetch(:predecessors, {}))
      scope = Verification::Scope.new(root: changes.root, paths: changes.paths,
        previous_paths: changes.previous_paths, previous_options: changes.previous_rspec_options)
      print_plan(changes, plan, options, impact, scope) unless evidence&.dig(:status) == "failed"
      run_verification(changes, plan, options, evidence, scope) if command == "verify"
    end

    def run_verification(changes, plan, options, evidence, scope)
      Verification.new(changes, plan, **options[:hooks], impact: options[:impact],
        fingerprint_policy: evidence.except(:error), size_outcome: evidence,
        recommendation: plan.recommendation(scope.to_h),
        receipt: options[:receipt] && Verification::Receipt.new(options[:receipt], root: changes.root)).run
    end

    def check_size(command, changes, options)
      return unless %w[check-size verify].include?(command)
      require_relative "policy"
      require_relative "size_check"
      policy = Policy.new(changes, path: options[:policy], trusted: options[:trusted_policy])
      limits = policy.effective_limits(options[:limits], trusted: options[:trusted_policy])
      violations = SizeCheck.new(changes, **limits).violations
      result = {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
                source: options[:trusted_policy] ? "trusted_base" : "worktree", limits: limits,
                uncertain_references: policy.uncertain_references}
      if violations.any?
        return result.merge(status: "failed", error: violations.join("\n")) if command == "verify" && options[:receipt]
        raise ArgumentError, violations.join("\n")
      end
      puts "Ruby size check passed against #{changes.base}"
      result.merge(status: "passed")
    end

    def load_plan_support(options)
      require_relative "verification/spec_plan"
      require_relative "verification/scope"
      require_relative "presentation/plan_formatter"
      require_relative "audit" if options[:impact]
    end

    def parse(command, args)
      options = {base: ENV["ACTIVEIMPACT_BASE"], limits: {}, hooks: {}, impact: command == "impact"}
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: activeimpact #{command} [options]"
        opts.on("--base REF", "Compare with the merge base of REF and HEAD") { |ref| options[:base] = ref }
        size_options(opts, options[:limits], options) if %w[check-size verify].include?(command)
        hook_options(opts, options[:hooks]) if command == "verify"
        opts.on("--receipt PATH", "Write verification results to a new local JSON file") { |path| options[:receipt] = path } if command == "verify"
        opts.on("--impact", "Include callers and their specs") { options[:impact] = true } if command == "verify"
        opts.on("--explain", "Explain selection reasons and one caller path") { options[:explain] = true } if %w[impact verify].include?(command)
        output_options(opts, options, command) if %w[plan impact verify].include?(command)
      end
      parser.parse!(args)
      validate_options(command, args, options, parser)
      Presentation::Summary.validate(options) if options[:summary]
      options
    end

    def output_options(opts, options, command)
      opts.on("--verbose", "List all paths and warning diagnostics") { options[:verbose] = true }
      opts.on("--format FORMAT", %w[text markdown], "Select human output format") { |format| options[:format] = format } if command == "impact"
      if %w[plan impact].include?(command)
        require_relative "presentation/summary"
        Presentation::Summary.options(opts, options, "Print the plan as JSON")
      end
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

    def hook_options(opts, hooks)
      opts.on("--quality PATH", "Executable to run before RSpec") { |path| hooks[:quality] = path }
      opts.on("--prepare PATH", "Executable to run before system specs") { |path| hooks[:prepare] = path }
      opts.on("--coverage", "Set coverage variables for RSpec") { hooks[:coverage] = true }
    end

    def print_plan(changes, plan, options, impact, scope)
      formatter = Presentation::PlanFormatter.new(changes: changes, plan: plan, impact: impact,
        verification_scope: scope, format: options[:format] || "text", json: options[:json],
        verbose: options[:verbose], explain: options[:explain], summary: options[:summary])
      puts formatter.render
    end
  end
end
