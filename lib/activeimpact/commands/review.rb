# frozen_string_literal: true

require "optparse"
require_relative "../presentation/review"

module ActiveImpact
  module Commands
    class Review
      def run(args)
        changes = nil
        options = {}
        parse(args, options)
        if options[:help]
          puts options[:parser]
          return 0
        end
        changes = build_changes(options)
        report = build_report(changes, options)
        puts Presentation::Review.new(report).render(summary: options[:summary])
        report.fetch(:exit_code)
      rescue
        print_failure(changes, options[:summary])
      end

      private

      def parse(args, options)
        options.merge!(base: ENV["ACTIVEIMPACT_BASE"], limits: {}, summary: false)
        parser = option_parser(options)
        parser.parse!(args)
        validate_options(options, args)
        options.merge!(parser: parser)
      end

      def option_parser(options)
        OptionParser.new do |opts|
          opts.banner = "Usage: activeimpact review --base REF --json [--summary] [options]"
          opts.on("--base REF", "Compare with the merge base of REF and HEAD") { |ref| options[:base] = ref }
          opts.on("--json", "Print the full review report as JSON") { options[:json] = true }
          opts.on("--summary", "Bound findings and include omission counts") { options[:summary] = true }
          opts.on("--method-limit N", Integer, "Maximum method body lines (15)") { |n| options[:limits][:method_limit] = n }
          opts.on("--type-limit N", Integer, "Maximum class or module body lines (150)") { |n| options[:limits][:type_limit] = n }
          opts.on("--policy PATH", "Select a repository-relative YAML policy file") { |path| options[:policy] = path }
          opts.on("--trusted-policy", "Read the selected policy from the explicit base") { options[:trusted_policy] = true }
          opts.on("-h", "--help", "Show this help") { options[:help] = true }
        end
      end

      def validate_options(options, args)
        return if options[:help]
        raise ArgumentError unless args.empty?
        raise ArgumentError unless options[:json] && options[:base]
        raise ArgumentError if options[:summary] && !options[:json]
        raise ArgumentError if options[:trusted_policy] && !options[:base]
        raise ArgumentError if options[:limits].values.any? { |limit| !limit.positive? }
      end

      def build_changes(options)
        require_relative "../changes"
        Changes.new(base: options[:base])
      end

      def build_report(changes, options)
        require_relative "../policy"
        require_relative "../review"
        policy = Policy.new(changes, path: options[:policy], trusted: options[:trusted_policy])
        limits = policy.effective_limits(options[:limits], trusted: options[:trusted_policy])
        fingerprint = Verification::WorktreeFingerprint.new(changes, targets: [], options: {command: "review"},
          policy: {path: policy.path, present: policy.source_present, source_digest: policy.source_digest,
                   source: policy_source(options), limits: limits, uncertain_references: policy.uncertain_references})
        starting_observation = fingerprint.capture
        ::ActiveImpact::Review.new(changes, policy: policy, limits: limits, policy_source: policy_source(options),
          fingerprint: fingerprint, starting_observation: starting_observation).to_h
      end

      def policy_source(options)
        return "trusted_base" if options[:trusted_policy]
        options[:policy] ? "selected_file" : "worktree"
      end

      def print_failure(changes, summary)
        require_relative "../review"
        report = ::ActiveImpact::Review.failure(changes: changes)
        puts Presentation::Review.new(report).render(summary: summary)
        4
      end
    end
  end
end
