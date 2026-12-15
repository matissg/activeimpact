# frozen_string_literal: true

require "bundler/gem_tasks"
require "rbconfig"
require "rspec/core/rake_task"
require_relative "bin/agent/parallel_rspec"

parallel_workers, run_seed = begin
  [ActiveImpactParallelRSpec.worker_count, ActiveImpactParallelRSpec.seed]
rescue ArgumentError => error
  abort error.message
end

RSpec::Core::RakeTask.new(:spec) do |task|
  task.rspec_opts = ["--seed", run_seed.to_s] if run_seed
end

require "standard/rake"

task :full_spec do
  filtered = ENV["SPEC"] || !ENV.fetch("SPEC_OPTS", "").empty?
  if filtered || parallel_workers == 1
    Rake::Task["spec"].invoke
  else
    command = [RbConfig.ruby, "bin/agent/parallel_rspec.rb"]
    command.concat(["--seed", run_seed.to_s]) if run_seed
    sh(*command)
  end
end

task default: %i[full_spec standard]
