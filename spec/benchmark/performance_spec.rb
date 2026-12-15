# frozen_string_literal: true

require_relative "../../benchmark/performance/operation"
require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe ActiveImpactBenchmark::Operation do
  subject(:operation) { described_class.new({"operation" => "snapshot", "root" => Dir.pwd}) }

  it "rejects missing or incomplete analysis results" do
    expect { operation.validate(0, {}) }.to raise_error(ArgumentError, "snapshot was incomplete")
    expect { operation.validate(0, complete: false) }.to raise_error(ArgumentError, "snapshot was incomplete")
  end

  it "requires session startup to save exactly one state file" do
    startup = described_class.new({"operation" => "session_start", "root" => Dir.pwd})

    expect { startup.validate(0, state_files: 0) }.to raise_error(ArgumentError, "session_start was incomplete")
    expect { startup.validate(0, state_files: 1) }.not_to raise_error
  end

  it "ignores only known analyzer metadata and preserves nested semantic data" do
    first = operation.signature(0, '{"version":"alpha.4","analyzer_version":"alpha.4","seconds":1,"architecture":{"analyzer_version":"alpha.4"},"snapshot":{"analyzer_version":"alpha.4","complete":true,"warnings":[],"targets":["spec/a"],"report":{"version":1,"seconds":2}}}', "", {})
    same = operation.signature(0, '{"version":"candidate","analyzer_version":"candidate","seconds":3,"architecture":{"analyzer_version":"candidate"},"snapshot":{"analyzer_version":"candidate","complete":true,"warnings":[],"targets":["spec/a"],"report":{"version":1,"seconds":2}}}', "", {})
    changed = operation.signature(0, '{"version":"candidate","analyzer_version":"candidate","seconds":3,"architecture":{"analyzer_version":"candidate"},"snapshot":{"analyzer_version":"candidate","complete":false,"warnings":["parse"],"targets":["spec/b"],"report":{"version":1,"seconds":2}}}', "", {})

    expect(same).to eq(first)
    expect(changed).not_to eq(first)
  end

  it "loads the analyzer from the worker's requested source root" do
    Dir.mktmpdir do |source|
      request = JSON.generate(source: source, root: Dir.pwd, operation: "snapshot", warmup: 0, repetitions: 1)
      _output, error, status = Open3.capture3(RbConfig.ruby, "-Ilib", "benchmark/performance.rb",
        "--worker", stdin_data: request)

      expect(status).not_to be_success
      expect(error).to include("Worker loaded ActiveImpact outside requested source")
    end
  end
end
