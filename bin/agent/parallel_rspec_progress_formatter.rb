# frozen_string_literal: true

require "rspec/core"

module ActiveImpactParallelRSpec
  class ProgressFormatter
    RSpec::Core::Formatters.register self, :start, :example_passed, :example_failed, :example_pending

    def initialize(output)
      @output, @completed, @total = output, 0, 0
      @worker = ENV.fetch("ACTIVEIMPACT_RSPEC_WORKER_ID", "?")
      @output.sync = true if @output.respond_to?(:sync=)
    end

    def start(notification)
      @total = notification.count
    end

    def example_passed(_notification)
      record("passed")
    end

    def example_failed(_notification)
      record("failed")
    end

    def example_pending(_notification)
      record("pending")
    end

    private

    def record(status)
      @completed += 1
      return unless (@completed % 10).zero? || @completed == @total
      @output.puts("Worker #{@worker}: #{@completed}/#{@total} examples complete (last #{status}).")
      @output.flush
    end
  end
end

RSpec.configure do |config|
  config.example_status_persistence_file_path = ENV["ACTIVEIMPACT_RSPEC_STATUS_PATH"] if ENV["ACTIVEIMPACT_RSPEC_STATUS_PATH"]
end
