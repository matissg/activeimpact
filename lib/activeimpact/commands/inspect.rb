# frozen_string_literal: true

require "json"
require "optparse"
require_relative "../presentation/summary"

module ActiveImpact
  module Commands
    class Inspect
      def run(args)
        require_relative "../audit"
        options = parse(args)
        result = ::ActiveImpact::Audit.new(".").inspect_file(args.first)
        return print_inspection(result) unless options[:json]
        puts JSON.generate(options[:summary] ? Presentation::Summary.inspection(result) : result)
      end

      private

      def parse(args)
        options = {}
        parser = OptionParser.new do |opts|
          opts.banner = "Usage: activeimpact inspect PATH [options]"
          Presentation::Summary.options(opts, options, "Print full inspection evidence as JSON")
        end
        parser.parse!(args)
        Presentation::Summary.validate(options)
        raise ArgumentError, parser.to_s unless args.one?
        options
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
        groups.lazy.flat_map do |path, references|
          references.map { |reference| "#{path}:#{reference[:line] || "?"} #{reference[:kind]} #{reference[:detail]}" }
        end.first(5).join(", ")
      end

      def spec_examples(matches)
        matches.lazy.flat_map do |path, evidence|
          evidence.map { |item| "#{path} (#{item[:match]} from #{item[:source]})" }
        end.first(5).join(", ")
      end
    end
  end
end
