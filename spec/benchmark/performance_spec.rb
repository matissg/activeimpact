# frozen_string_literal: true

require_relative "../../benchmark/performance/operation"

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

  it "keeps nested report data in signatures while ignoring root timing metadata" do
    first = operation.signature(0, '{"analyzer_version":"alpha.4","seconds":1,"architecture":{"analyzer_version":"alpha.4"},"report":{"version":1,"seconds":2}}', "", {})
    same = operation.signature(0, '{"analyzer_version":"candidate","seconds":3,"architecture":{"analyzer_version":"candidate"},"report":{"version":1,"seconds":2}}', "", {})
    changed = operation.signature(0, '{"analyzer_version":"candidate","seconds":3,"architecture":{"analyzer_version":"candidate"},"report":{"version":2,"seconds":2}}', "", {})

    expect(same).to eq(first)
    expect(changed).not_to eq(first)
  end
end
