# frozen_string_literal: true

require "optparse"
require "json"
require_relative "changes"
require_relative "size_check"
require_relative "spec_plan"
require_relative "verification"

module ActiveImpact
  class CLI
    USAGE = <<~TEXT
      Usage: activeimpact COMMAND [options]
        scan [PATH]       Inventory Ruby files by size
        audit [ROOT]      Report Ruby and Rails references and review evidence
        check-size        Reject new or growing oversized Ruby definitions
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
      in ["check-size" | "plan" | "impact" | "verify" => command, *options] then changed(command, options)
      else raise ArgumentError, USAGE
      end
      0
    rescue ArgumentError, OptionParser::ParseError, SystemCallError => error
      warn error.message
      1
    end

    private

    def audit(args)
      require_relative "audit"
      require_relative "audit/report_writer"
      json = verbose = output = nil
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: activeimpact audit [ROOT] [options]"
        opts.on("--json", "Print the full audit as JSON") { json = true }
        opts.on("--verbose", "List warnings and individual files instead of the summary") { verbose = true }
        opts.on("--output DIR", "Write reports to a new directory") { |dir| output = dir }
      end
      parser.parse!(args)
      raise ArgumentError, parser.to_s if args.length > 1
      report = Audit.new(args.fetch(0, ".")).report
      Audit::ReportWriter.new(report).write(output) if output
      return puts JSON.generate(report) if json
      verbose ? print_audit(report) : print_summary(report, output)
    end

    def print_summary(report, output)
      files = report[:files]
      counts = files.map { |file| file[:classification] }.tally
      puts "ActiveImpact audit · #{files.size} files · #{report[:edges].size} references"
      puts "Discovery #{report[:complete] ? "complete" : "incomplete"} · incomplete files #{counts.fetch(:incomplete, 0)} · warnings #{report[:warnings].size}"
      puts "#{counts.fetch(:entrypoint_reachable, 0)} reachable from entry points · #{counts.fetch(:no_reference_in_scope, 0)} without references in scope"
      puts "#{counts.fetch(:dynamic_only, 0)} dynamic only · #{counts.fetch(:spec_only, 0)} spec only · duplicate groups #{report[:duplicates].size}"
      puts "Review missing references manually before removing code."
      puts output ? "Report saved to #{File.join(output, "summary.md")}" : "Use --verbose for details or --output DIR to save reports."
    end

    def print_audit(report)
      puts report[:limitations], report[:warnings]
      report[:files].each { |file| puts [file[:classification], file[:path]].join("\t") }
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
      changes = Changes.new(base: options[:base])
      if %w[check-size verify].include?(command)
        violations = SizeCheck.new(changes, **options[:limits]).violations
        raise ArgumentError, violations.join("\n") if violations.any?
        puts "Ruby size check passed against #{changes.base}"
      end
      return if command == "check-size"
      require_relative "audit" if options[:impact]
      impact = options[:impact] ? Audit.impact(changes) : {}
      plan = SpecPlan.new(changes, affected: impact.fetch(:affected, []))
      print_plan(changes, plan, options[:json], impact)
      Verification.new(changes, plan, **options[:hooks]).run if command == "verify"
    end

    def parse(command, args)
      options = {base: ENV["ACTIVEIMPACT_BASE"], limits: {}, hooks: {}, impact: command == "impact"}
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: activeimpact #{command} [options]"
        opts.on("--base REF", "Compare with the merge base of REF and HEAD") { |ref| options[:base] = ref }
        size_options(opts, options[:limits]) if %w[check-size verify].include?(command)
        hook_options(opts, options[:hooks]) if command == "verify"
        opts.on("--impact", "Include callers and their specs") { options[:impact] = true } if command == "verify"
        opts.on("--json", "Print the plan as JSON") { options[:json] = true } if %w[plan impact].include?(command)
      end
      parser.parse!(args)
      raise ArgumentError, parser.to_s unless args.empty?
      raise ArgumentError, "Limits must be positive" unless options[:limits].values.all?(&:positive?)
      options
    end

    def size_options(opts, limits)
      opts.on("--method-limit N", Integer, "Maximum method body lines (15)") { |n| limits[:method_limit] = n }
      opts.on("--type-limit N", Integer, "Maximum class or module body lines (150)") { |n| limits[:type_limit] = n }
    end

    def hook_options(opts, hooks)
      opts.on("--quality PATH", "Executable to run before RSpec") { |path| hooks[:quality] = path }
      opts.on("--prepare PATH", "Executable to run before system specs") { |path| hooks[:prepare] = path }
      opts.on("--coverage", "Set coverage variables for RSpec") { hooks[:coverage] = true }
    end

    def print_plan(changes, plan, json, impact)
      return puts JSON.generate(base: changes.base, changed: changes.paths, **plan.to_h, **impact) if json
      puts "Changes against #{changes.base}", changes.paths
      puts "Affected files", impact[:affected] if impact[:affected]
      warn impact[:warnings] if impact[:warnings]&.any?
      puts "RSpec targets (#{plan.targets.size})", plan.targets
      warn "Unmapped files", plan.unmapped if plan.unmapped.any?
    end
  end
end
