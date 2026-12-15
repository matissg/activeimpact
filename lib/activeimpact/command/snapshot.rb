# frozen_string_literal: true

require "fileutils"
require "json"
require "optparse"
require "tempfile"
require_relative "../presentation/summary"

module ActiveImpact
  module Command
    class Snapshot
      SCHEMA_VERSION = 1
      WARNING_LIMIT = 4
      private_constant :SCHEMA_VERSION, :WARNING_LIMIT

      def run(args)
        require_relative "../audit"
        options = parse(args)
        baseline = Architecture::Snapshot.load(options[:compare]) if options[:compare]
        reject_collision(options)
        audit = ::ActiveImpact::Audit.new(options[:root])
        report = audit.report
        comparison = comparison_for(baseline, report, layout: audit.layout)
        save_snapshot(options[:save], report[:architecture]) if options[:save]
        if options[:json]
          data = options[:summary] ? Presentation::Summary.snapshot(report[:architecture], comparison) : payload(report[:architecture], comparison)
          return puts(JSON.generate(data))
        end

        print_overview(report[:architecture], comparison, options[:save])
      end

      private

      def parse(args)
        options = {root: ".", json: false}
        parser = OptionParser.new do |opts|
          opts.banner = "Usage: activeimpact snapshot [ROOT] [options]"
          Presentation::Summary.options(opts, options, "Print complete architecture JSON")
          opts.on("--save PATH", "Save a complete snapshot without reports") { |path| options[:save] = path }
          opts.on("--compare PATH", "Compare a prior complete architecture snapshot") { |path| options[:compare] = path }
        end
        parser.parse!(args)
        Presentation::Summary.validate(options)
        raise ArgumentError, parser.to_s if args.length > 1
        options[:root] = args.first if args.one?
        options
      end

      def reject_collision(options)
        return unless options[:save] && options[:compare]
        return unless File.expand_path(options[:save]) == File.expand_path(options[:compare])
        raise ArgumentError, "Snapshot output cannot replace its comparison input"
      end

      def comparison_for(baseline, report, layout:)
        return unless baseline
        Architecture::Comparison.new(baseline: baseline, current: report[:architecture],
          files: report[:files], edges: report[:edges], layout: layout)
      end

      def payload(snapshot, comparison)
        {schema_version: SCHEMA_VERSION, snapshot: snapshot, comparison: comparison&.to_h}
      end

      def save_snapshot(path, snapshot)
        target = File.expand_path(path)
        raise ArgumentError, "Snapshot path already exists: #{target}" if File.exist?(target) || File.symlink?(target)
        directory = File.dirname(target)
        FileUtils.mkdir_p(directory)
        Tempfile.create([".activeimpact-snapshot-", ".tmp"], directory) do |file|
          file.write(JSON.generate(snapshot) + "\n")
          file.flush
          file.fsync
          File.link(file.path, target)
        end
      rescue Errno::EEXIST
        raise ArgumentError, "Snapshot path already exists: #{File.expand_path(path)}"
      end

      def print_overview(snapshot, comparison, saved_path)
        totals = snapshot[:totals]
        puts "ActiveImpact snapshot · #{snapshot[:analyzer_version]} · discovery #{snapshot[:complete] ? "complete" : "incomplete"}"
        provenance = snapshot[:provenance]
        puts "Git #{provenance[:revision] || "unavailable"} · worktree #{provenance[:state]}"
        puts "Files #{totals[:indexed_files]} · application Ruby #{totals[:application][:files]} files / #{totals[:application][:physical_lines]} lines · library Ruby #{totals[:library][:files]} files / #{totals[:library][:physical_lines]} lines"
        puts "Specs #{totals[:specs][:files]} · test support #{totals[:test_support][:files]} · test inputs #{totals[:tests][:files]} · templates #{totals[:templates][:files]} · methods #{totals[:methods]} · long methods #{totals[:long_methods]}"
        print_warnings(snapshot[:warnings])
        comparison&.summary_lines&.each { |line| puts line }
        snapshot[:review_leads].each { |lead| puts "Review lead · #{lead[:location]} · #{lead[:metric]} #{lead[:value]} · #{lead[:reason]}" }
        puts "Saved complete snapshot to #{saved_path}" if saved_path
        puts "Full detail: activeimpact audit ROOT --output DIR; inspect a source with activeimpact inspect PATH."
      end

      def print_warnings(warnings)
        rows = warnings.sort_by { |kind, count| [-count, kind] }
        shown = rows.first(WARNING_LIMIT).map { |kind, count| "#{kind} #{count}" }
        omitted = rows.size - shown.size
        summary = rows.empty? ? "none" : shown.join(", ")
        summary += ", #{omitted} more kinds" if omitted.positive?
        puts "Warnings #{warnings.values.sum} · #{summary} · full diagnostics: activeimpact audit ROOT --verbose"
      end
    end
  end
end
