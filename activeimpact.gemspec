# frozen_string_literal: true

require_relative "lib/activeimpact/version"

Gem::Specification.new do |spec|
  spec.name = "activeimpact"
  spec.version = ActiveImpact::VERSION
  spec.authors = ["Matiss"]
  spec.email = ["27437215+matissg@users.noreply.github.com"]
  spec.summary = "Analyze Ruby and Rails change impact and select focused RSpec tests with Prism."
  spec.homepage = "https://github.com/matissg/activeimpact"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2.0"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"

  spec.files = Dir["lib/**/*.rb", "sig/**/*.rbs", "docs/**/*.md", "examples/codex/**/*.{rb,json,md}",
    "examples/github-actions/activeimpact-trusted-review.yml", "examples/github-actions/activeimpact-ci-report.yml",
    "examples/github-actions/build-activeimpact-ci-report.rb", "exe/activeimpact",
    "LICENSE.txt", "README.md", "CHANGELOG.md", "CODE_OF_CONDUCT.md"]
  spec.bindir = "exe"
  spec.executables = ["activeimpact"]
  spec.add_dependency "prism", "~> 1.0"
  spec.add_dependency "rexml", ">= 3.4.4", "< 4.0"
end
