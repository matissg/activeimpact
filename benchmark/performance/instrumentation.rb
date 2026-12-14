# frozen_string_literal: true

require "open3"

module ActiveImpactBenchmark
  class Instrumentation
    class << self
      attr_accessor :parses, :git_open3_calls, :git_system_calls, :last_report, :targets

      def install
        require "prism"
        Prism.singleton_class.prepend(Parser)
        Open3.singleton_class.prepend(Open3Calls)
        Kernel.prepend(System)
        require "activeimpact/audit"
        ActiveImpact::Audit.prepend(Report)
      end

      def reset
        self.parses = 0
        self.git_open3_calls = 0
        self.git_system_calls = 0
        self.last_report = nil
        self.targets = []
      end

      def capture_review_targets
        ActiveImpact::Review.prepend(ReviewTargets)
      end

      def git_command?(arguments)
        command = arguments.flatten.find { |value| value.is_a?(String) }
        command && File.basename(command) == "git"
      end
    end

    module Parser
      def parse(*arguments, **options)
        ActiveImpactBenchmark::Instrumentation.parses += 1
        super
      end
    end

    module Open3Calls
      def capture3(*arguments, **options, &block)
        counter = ActiveImpactBenchmark::Instrumentation
        counter.git_open3_calls += 1 if counter.git_command?(arguments)
        super
      end
    end

    module System
      def system(*arguments, **options, &block)
        counter = ActiveImpactBenchmark::Instrumentation
        counter.git_system_calls += 1 if counter.git_command?(arguments)
        super
      end
    end

    module Report
      def report
        super.tap { |report| ActiveImpactBenchmark::Instrumentation.last_report = report }
      end
    end

    module ReviewTargets
      def to_h
        super.tap { ActiveImpactBenchmark::Instrumentation.targets = instance_variable_get(:@plan).targets }
      end
    end

    private_constant :Parser, :Open3Calls, :System, :Report, :ReviewTargets
  end
end
