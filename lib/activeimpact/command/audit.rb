# frozen_string_literal: true

require "json"
require "optparse"

module ActiveImpact
  module Command
    class Audit
      def run(args)
        require_relative "../audit"
        require_relative "../presentation/report_writer"
        options = parse(args)
        baseline = Architecture::Snapshot.load(options[:compare]) if options[:compare]
        audit = ::ActiveImpact::Audit.new(options[:root])
        report = audit.report
        comparison = add_comparison(report, baseline, layout: audit.layout)
        Presentation::ReportWriter.new(report, layout: audit.layout).write(options[:output]) if options[:output]
        return puts JSON.generate(report) if options[:json]
        options[:verbose] ? print_verbose(report, comparison) : print_summary(report, comparison, options[:output])
      end

      private

      def parse(args)
        options = {root: ".", json: false, verbose: false}
        parser = OptionParser.new do |opts|
          opts.banner = "Usage: activeimpact audit [ROOT] [options]"
          opts.on("--json", "Print the full audit as JSON") { options[:json] = true }
          opts.on("--verbose", "List warnings and individual files instead of the summary") { options[:verbose] = true }
          opts.on("--output DIR", "Write reports to a new directory") { |dir| options[:output] = dir }
          opts.on("--compare PATH", "Compare a prior architecture snapshot") { |path| options[:compare] = path }
        end
        parser.parse!(args)
        raise ArgumentError, parser.to_s if args.length > 1
        options[:root] = args.first if args.one?
        options
      end

      def add_comparison(report, baseline, layout:)
        return unless baseline
        comparison = Architecture::Comparison.new(baseline: baseline, current: report[:architecture],
          files: report[:files], edges: report[:edges], layout: layout)
        report[:comparison] = comparison.to_h
        comparison
      end

      def print_summary(report, comparison, output)
        print_overview(report, comparison)
        puts "Review missing references manually before removing code."
        puts output ? "Report saved to #{File.join(output, "summary.md")}" : "Use --verbose for details or --output DIR to save reports."
      end

      def print_inventory_summary(report)
        files = report[:files]
        counts = files.map { |file| file[:classification] }.tally
        provenance = report[:architecture][:provenance]
        puts "ActiveImpact #{VERSION} audit · #{files.size} files · #{report[:edges].size} references"
        puts "Discovery #{report[:complete] ? "complete" : "incomplete"} · incomplete files #{counts.fetch(:incomplete, 0)} · warnings #{report[:warnings].size}"
        puts "Git #{provenance[:revision] || "unavailable"} · worktree #{provenance[:state]}"
        puts "#{counts.fetch(:entrypoint_reachable, 0)} reachable from entry points · #{counts.fetch(:no_reference_in_scope, 0)} without references in scope"
        puts "#{counts.fetch(:dynamic_only, 0)} dynamic only · #{counts.fetch(:spec_only, 0)} spec only · duplicate groups #{report[:duplicates].size}"
      end

      def print_verbose(report, comparison)
        print_overview(report, comparison, verbose: true)
        puts report[:limitations], report[:warnings]
        report[:files].each { |file| puts [file[:classification], file[:path]].join("\t") }
      end

      def print_overview(report, comparison, verbose: false)
        totals = report[:architecture][:totals]
        print_inventory_summary(report)
        puts "Architecture · #{totals[:application][:files]} application Ruby files / #{totals[:application][:physical_lines]} lines · #{totals[:library][:files]} library Ruby files / #{totals[:library][:physical_lines]} lines"
        puts "Specs #{totals[:specs][:files]} · test support #{totals[:test_support][:files]} · test inputs #{totals[:tests][:files]} · templates #{totals[:templates][:files]}"
        comparison&.summary_lines(verbose: verbose)&.each { |line| puts line }
        report[:architecture][:review_leads].first(2).each do |lead|
          puts "Review lead · #{lead[:location]} · #{lead[:metric]} #{lead[:value]} · #{lead[:reason]}"
        end
      end
    end
  end
end
