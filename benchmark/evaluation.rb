# frozen_string_literal: true

require "json"
require_relative "evaluation/summarizer"

if ARGV.length != 1
  warn "Usage: ruby benchmark/evaluation.rb METRICS.json"
  exit 64
end

begin
  document = JSON.parse(File.read(ARGV.fetch(0)))
  puts JSON.pretty_generate(ActiveImpactWorkflowEvaluation::Summarizer.new(document).to_h)
rescue SystemCallError
  warn "Cannot read evaluation input."
  exit 2
rescue JSON::ParserError
  warn "Evaluation input is not valid JSON."
  exit 2
rescue ArgumentError => error
  warn error.message
  exit 2
end
