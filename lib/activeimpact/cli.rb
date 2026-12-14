# frozen_string_literal: true

require "optparse"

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
        evidence          Assess whether existing verification covers the changes
        version           Print the gem version

      Run from the target project root. Only verify runs project hooks or tests.
      Run activeimpact COMMAND --help for options.
    TEXT
    private_constant :USAGE

    def run(args)
      case args
      in ["version" | "--version" | "-v"] then puts VERSION
      in ["--help" | "-h"] | [] then puts USAGE
      in ["scan", *options] then scan(options)
      in ["audit", *options] then audit(options)
      in ["snapshot", *options] then snapshot(options)
      in ["inspect", *options] then run_inspect(options)
      in ["review", *options] then return run_review(options)
      in ["verify" | "check-size" | "plan" | "impact" | "evidence" => command, *options] then result = run_changed(command, options)
      else raise ArgumentError, USAGE
      end
      result || 0
    rescue ArgumentError, OptionParser::ParseError, SystemCallError => error
      warn error.message
      1
    end

    private

    def run_changed(command, args)
      require_relative "commands/changed"
      Commands::Changed.new.run(command, args)
    end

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
  end
end
