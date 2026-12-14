# frozen_string_literal: true

module ActiveImpact
  module Command
    module ReviewOptions
      def self.add_base(opts, options)
        opts.on("--base REF", "Compare with the merge base of REF and HEAD") { |ref| options[:base] = ref }
      end

      def self.add_size_limits(opts, options)
        opts.on("--method-limit N", Integer, "Maximum method body lines (15)") { |n| options[:limits][:method_limit] = n }
        opts.on("--type-limit N", Integer, "Maximum class or module body lines (150)") { |n| options[:limits][:type_limit] = n }
        opts.on("--policy PATH", "Select a repository-relative YAML policy file") { |path| options[:policy] = path }
        opts.on("--trusted-policy", "Read the selected policy from an explicit base") { options[:trusted_policy] = true }
      end
    end
  end
end
