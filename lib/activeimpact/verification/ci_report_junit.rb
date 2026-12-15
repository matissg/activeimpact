# frozen_string_literal: true

require "rexml/parsers/pullparser"

module ActiveImpact
  class Verification::CiReportJunit
    MAX_DEPTH = 32
    MAX_EVENTS = 400_000
    MAX_EXAMPLES = 100_000
    ELEMENTS = %w[testsuites testsuite testcase failure error skipped rerunFailure rerunError system-out system-err].freeze

    def self.read(source, expected_suite:)
      raise ArgumentError if source.match?(/<!\s*(?:DOCTYPE|ENTITY)/i) || source.include?("\0") ||
        source.match?(/<\?xml[^>]*encoding=["'](?!UTF-8["'])/i)
      Parser.new(expected_suite).read(source)
    rescue REXML::ParseException
      raise ArgumentError
    end

    class Parser
      def initialize(expected_suite)
        @expected_suite, @stack, @ids = expected_suite, [], Set.new
        @totals = %i[examples failures errors skipped unattributed_errors retries retry_failures retry_errors duplicates].to_h do |key|
          [key, 0]
        end
        @events = 0
      end

      def read(source)
        parser = REXML::Parsers::PullParser.new(source)
        consume_events(parser)
        raise ArgumentError unless @stack.empty? && @root_seen && @suite_count.to_i.positive?
        @totals
      end

      private

      def consume_events(parser)
        consume(parser.pull) while parser.has_next?
      end

      def consume(event)
        @events += 1
        raise ArgumentError if @events > MAX_EVENTS
        case event.event_type
        when :start_element then start(event[0], event[1])
        when :end_element then finish(event[0])
        when :xmldecl then xml_declaration(event)
        when :text, :cdata then nil
        else raise ArgumentError
        end
        true
      end

      def start(name, attributes)
        raise ArgumentError unless ELEMENTS.include?(name) && @stack.size < Verification::CiReportJunit::MAX_DEPTH
        validate_start(name, attributes)
        @stack << name
      end

      def validate_start(name, attributes)
        parent = @stack.last
        return start_root(name, attributes) if @stack.empty?
        return start_suite(attributes) if name == "testsuite" && parent == "testsuites"
        return start_testcase(attributes) if name == "testcase" && parent == "testsuite"
        return testcase_child(name) if @stack.include?("testcase")
        raise ArgumentError if %w[testsuites testsuite testcase].include?(name)
        raise ArgumentError unless %w[system-out system-err].include?(name) && parent == "testsuite"
      end

      def start_root(name, attributes)
        valid_name = attributes["name"] == @expected_suite || (name == "testsuites" && attributes["name"].nil?)
        raise ArgumentError if @root_seen || !%w[testsuites testsuite].include?(name) || !valid_name
        @root_seen = true
        @root_counts = root_counts(attributes) if name == "testsuites"
        start_suite(attributes) if name == "testsuite"
      end

      def root_counts(attributes)
        %w[tests failures errors skipped].filter_map do |name|
          [name.to_sym, count(attributes, name)] if attributes.key?(name)
        end.to_h
      end

      def start_suite(attributes)
        raise ArgumentError if @suite_counts
        @suite_counts = suite_counts(attributes)
        @suite_stats = {examples: 0, failures: 0, errors: 0, skipped: 0}
      end

      def suite_counts(attributes)
        {examples: count(attributes, "tests"), failures: count(attributes, "failures"),
         errors: count(attributes, "errors"), skipped: count(attributes, "skipped")}
      end

      def count(attributes, name)
        value = Integer(attributes.fetch(name, (name == "tests") ? nil : "0"), 10)
        raise ArgumentError unless value.between?(0, MAX_EXAMPLES)
        value
      end

      def start_testcase(attributes)
        name, klass = attributes.values_at("name", "classname")
        raise ArgumentError if @current || name.to_s.empty? || klass.to_s.empty?
        @current = {id: [klass, name], attempt: Integer(attributes.fetch("attempt", "1"), 10),
                    failures: 0, errors: 0, skipped: 0, retry_failures: 0, retry_errors: 0}
        raise ArgumentError unless @current[:attempt].between?(1, 100)
      end

      def testcase_child(name)
        return if %w[system-out system-err].include?(name)
        key = {"failure" => :failures, "error" => :errors, "skipped" => :skipped,
               "rerunFailure" => :retry_failures, "rerunError" => :retry_errors}[name]
        raise ArgumentError unless key
        @current[key] += 1
      end

      def finish(name)
        raise ArgumentError unless @stack.last == name
        finish_testcase if name == "testcase"
        finish_suite if name == "testsuite"
        @stack.pop
        finish_root if @stack.empty?
      end

      def finish_testcase
        raise ArgumentError unless @current
        raise ArgumentError if @current.values_at(:failures, :errors, :skipped).any? { |count| count > 1 }
        @suite_stats[:examples] += 1
        %i[failures errors skipped].each { |key| @suite_stats[key] += @current[key] }
        %i[failures errors skipped].each { |key| @totals[key] += @current[key] }
        @totals[:retries] += [@current[:attempt] - 1, @current[:retry_failures] + @current[:retry_errors]].max
        %i[retry_failures retry_errors].each { |key| @totals[key] += @current[key] }
        @totals[:duplicates] += 1 unless @ids.add?(@current[:id])
        @totals[:examples] += 1
        raise ArgumentError if @totals[:examples] > MAX_EXAMPLES
        @current = nil
      end

      def finish_suite
        external_errors = @suite_counts[:errors] - @suite_stats[:errors]
        raise ArgumentError if external_errors.negative?
        observed = @suite_stats.merge(errors: @suite_counts[:errors])
        raise ArgumentError unless @suite_counts == observed
        @totals[:errors] += external_errors
        @totals[:unattributed_errors] += external_errors
        @suite_count = (@suite_count || 0) + 1
        @suite_counts = @suite_stats = nil
      end

      def finish_root
        raise ArgumentError unless @stack.empty?
        expected = {tests: @totals[:examples], failures: @totals[:failures],
                    errors: @totals[:errors], skipped: @totals[:skipped]}
        raise ArgumentError unless @root_counts.to_h.all? { |key, value| expected.fetch(key) == value }
      end

      def xml_declaration(event)
        encoding = event[1].is_a?(Hash) ? event[1]["encoding"] : nil
        raise ArgumentError if encoding && encoding.casecmp("UTF-8") != 0
      end
    end
  end
end
