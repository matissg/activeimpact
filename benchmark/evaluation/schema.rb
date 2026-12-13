# frozen_string_literal: true

module ActiveImpactWorkflowEvaluation
  CONDITIONS = %w[baseline agents_only guidance_with_hooks].freeze
  RUN_METRICS = %w[interventions retries elapsed_seconds input_tokens cached_input_tokens output_tokens].freeze
  COMPARISON_METRICS = %w[pass_rate missed_behavior_rate].concat(RUN_METRICS).freeze
  private_constant :CONDITIONS, :RUN_METRICS, :COMPARISON_METRICS

  class Schema
    ROOT_KEYS = %w[schema_version data_class protocol tasks].freeze
    PROTOCOL_KEYS = %w[starting_revision model effort context tools seed repetitions].freeze
    TASK_KEYS = %w[id acceptance_ids runs].freeze
    RUN_KEYS = %w[replicate condition order status assessed_behavior missed_behavior interventions retries elapsed_seconds usage].freeze
    USAGE_KEYS = %w[input_tokens cached_input_tokens output_tokens].freeze

    def initialize(document)
      @document = document
    end

    def validate!
      exact_keys!(@document, ROOT_KEYS, "$")
      raise ArgumentError, "invalid schema version" unless @document["schema_version"] == 1
      enum!(@document["data_class"], %w[synthetic private_local], "$.data_class")
      validate_protocol(@document["protocol"])
      validate_tasks(@document["tasks"])
      @document
    end

    private

    def validate_protocol(protocol)
      exact_keys!(protocol, PROTOCOL_KEYS, "$.protocol")
      raise ArgumentError, "invalid revision at $.protocol.starting_revision" unless
        protocol["starting_revision"].is_a?(String) && protocol["starting_revision"].match?(/\A[0-9a-f]{40,64}\z/)
      %w[model effort context].each { |key| identifier!(protocol[key], "$.protocol") }
      identifier_array!(protocol["tools"], "$.protocol.tools")
      integer!(protocol["seed"], "$.protocol.seed")
      integer!(protocol["repetitions"], "$.protocol.repetitions", minimum: 2)
    end

    def validate_tasks(tasks)
      array!(tasks, "$.tasks")
      raise ArgumentError, "evaluation requires at least two tasks" if tasks.size < 2
      ids = tasks.map { |task| validate_task(task) }
      raise ArgumentError, "task IDs must be unique" unless ids.uniq == ids
    end

    def validate_task(task)
      exact_keys!(task, TASK_KEYS, "$.tasks[]")
      id = identifier!(task["id"], "$.tasks[].id")
      acceptance_ids = identifier_array!(task["acceptance_ids"], "$.tasks[].acceptance_ids")
      validate_runs(task["runs"], acceptance_ids)
      id
    end

    def validate_runs(runs, acceptance_ids)
      array!(runs, "$.tasks[].runs")
      expected = @document.dig("protocol", "repetitions") * CONDITIONS.size
      raise ArgumentError, "every task requires all paired runs" unless runs.size == expected
      runs.each { |run| validate_run(run, acceptance_ids) }
      validate_pairs(runs)
    end

    def validate_run(run, acceptance_ids)
      exact_keys!(run, RUN_KEYS, "$.tasks[].runs[]")
      integer!(run["replicate"], "$.tasks[].runs[].replicate", minimum: 1)
      enum!(run["condition"], CONDITIONS, "$.tasks[].runs[].condition")
      integer!(run["order"], "$.tasks[].runs[].order", minimum: 1)
      enum!(run["status"], %w[passed failed timeout], "$.tasks[].runs[].status")
      validate_behavior(run, acceptance_ids)
      %w[interventions retries].each { |key| integer!(run[key], "$.tasks[].runs[].#{key}", nullable: true) }
      number!(run["elapsed_seconds"], "$.tasks[].runs[].elapsed_seconds", nullable: true)
      validate_usage(run["usage"])
    end

    def validate_behavior(run, acceptance_ids)
      assessed = run["assessed_behavior"]
      missed = run["missed_behavior"]
      raise ArgumentError, "behavior observations must be present together" if assessed.nil? != missed.nil?
      return if assessed.nil? && run["status"] != "passed"
      identifier_array!(assessed, "$.tasks[].runs[].assessed_behavior", allow_empty: true)
      identifier_array!(missed, "$.tasks[].runs[].missed_behavior", allow_empty: true)
      raise ArgumentError, "missed behavior must be assessed" unless (missed - assessed).empty?
      passed = run["status"] == "passed" && assessed.sort == acceptance_ids.sort && missed.empty?
      raise ArgumentError, "passed runs require every acceptance check" if run["status"] == "passed" && !passed
    end

    def validate_usage(usage)
      exact_keys!(usage, USAGE_KEYS, "$.tasks[].runs[].usage")
      USAGE_KEYS.each { |key| integer!(usage[key], "$.tasks[].runs[].usage", nullable: true) }
      input = usage["input_tokens"]
      cached = usage["cached_input_tokens"]
      raise ArgumentError, "cached input cannot exceed input tokens" if input && cached && cached > input
    end

    def validate_pairs(runs)
      groups = runs.group_by { |run| run["replicate"] }
      expected_replicates = (1..@document.dig("protocol", "repetitions")).to_a
      raise ArgumentError, "replicates must be complete" unless groups.keys.sort == expected_replicates
      groups.each_value do |group|
        raise ArgumentError, "conditions and randomized order must be complete" unless
          group.map { |run| run["condition"] }.sort == CONDITIONS.sort && group.map { |run| run["order"] }.sort == [1, 2, 3]
      end
    end

    def exact_keys!(value, expected, path)
      raise ArgumentError, "invalid fields at #{path}" unless value.is_a?(Hash) && value.keys.sort == expected.sort
    end

    def identifier_array!(value, path, allow_empty: false)
      valid = value.is_a?(Array) && (allow_empty || !value.empty?) && value.all? { |item| identifier?(item) }
      raise ArgumentError, "invalid list at #{path}" unless valid && value.uniq == value
      value
    end

    def identifier!(value, path)
      raise ArgumentError, "invalid identifier at #{path}" unless identifier?(value)
      value
    end

    def identifier?(value)
      value.is_a?(String) && value.match?(/\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}\z/)
    end

    def integer!(value, path, minimum: 0, nullable: false)
      return if nullable && value.nil?
      raise ArgumentError, "invalid integer at #{path}" unless value.is_a?(Integer) && value >= minimum
    end

    def number!(value, path, nullable: false)
      return if nullable && value.nil?
      raise ArgumentError, "invalid number at #{path}" unless value.is_a?(Numeric) && value >= 0 && value.to_f.finite?
    end

    def enum!(value, choices, path)
      raise ArgumentError, "invalid choice at #{path}" unless choices.include?(value)
    end

    def array!(value, path)
      raise ArgumentError, "invalid list at #{path}" unless value.is_a?(Array)
    end
  end

  private_constant :Schema
end
