# frozen_string_literal: true

require "json"
require "optparse"

module ActiveImpact
  module Commands
    class Inspect
      def run(args)
        require_relative "../audit"
        json = parse(args)
        result = ::ActiveImpact::Audit.new(".").inspect(args.first)
        json ? puts(JSON.generate(result)) : print_inspection(result)
      end

      private

      def parse(args)
        json = false
        parser = OptionParser.new do |opts|
          opts.banner = "Usage: activeimpact inspect PATH [options]"
          opts.on("--json", "Print full inspection evidence as JSON") { json = true }
        end
        parser.parse!(args)
        raise ArgumentError, parser.to_s unless args.one?
        json
      end

      def print_inspection(result)
        puts "ActiveImpact inspect · #{result[:path]} · #{result[:classification]}"
        puts "Declared constants: #{result[:constants].join(", ")}"
        puts "Incoming production callers (#{result[:incoming_production_callers].size} files): #{reference_examples(result[:incoming_production_callers])}"
        puts "Actual incoming spec references (#{result[:incoming_test_references].size} files): #{reference_examples(result[:incoming_test_references])}"
        puts "Outgoing dependencies (#{result[:outgoing_dependencies].size} files): #{result[:outgoing_dependencies].keys.first(5).join(", ")}"
        puts "Likely spec convention matches: #{spec_examples(result[:spec_matches])}"
        puts "Discovery · file #{result[:discovery][:file_complete] ? "complete" : "partial"} · project #{result[:discovery][:project_complete] ? "complete" : "partial"} · warnings #{result[:discovery][:warning_count]}"
        result[:methods].first(5).each { |method| puts "Method · #{method[:name]} · #{method[:decisions]} decisions · #{method[:lines]} body lines" }
        warnings = result[:local_uncertainty]
        warnings.first(5).each { |warning| puts "Local uncertainty · #{warning[:message]}" }
        puts "#{warnings.size - 5} more local warnings; use --json for full detail." if warnings.size > 5
      end

      def reference_examples(groups)
        groups.flat_map do |path, references|
          references.map { |reference| "#{path}:#{reference[:line] || "?"} #{reference[:kind]} #{reference[:detail]}" }
        end.first(5).join(", ")
      end

      def spec_examples(matches)
        matches.flat_map do |path, evidence|
          evidence.map { |item| "#{path} (#{item[:match]} from #{item[:source]})" }
        end.first(5).join(", ")
      end
    end
  end
end
