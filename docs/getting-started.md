# Getting started and upgrading

[Project README](../README.md) · [Guide index](README.md)

## Start here

Use Ruby 3.2 or newer. The gemspec declares Ruby `>= 3.2.0`. Analysis runs in
the target project's working directory. It does not boot Rails, need a sibling
checkout, write global configuration, or require a hosted account.

Check the [RubyGems versions page](https://rubygems.org/gems/activeimpact/versions)
for `0.1.0.alpha.8`. If it is unavailable, follow the
[local candidate instructions](contributing.md#install-a-local-candidate).
For a published version, pin it in the target project's Gemfile.

```ruby
source "https://rubygems.org"

group :development, :test do
  gem "activeimpact", "= 0.1.0.alpha.8", require: false
end
```

Then install it and check the version from the project root:

```sh
bundle install
bundle exec activeimpact version
```

`require: false` keeps Bundler from loading the gem into the application. The
`activeimpact` executable is available through `bundle exec` without adding a
runtime require. For source development, clone this repository and use the
development commands in the [contributing guide](contributing.md).

Run project commands from the target project's root, including when a Rails
application is nested inside a larger checkout. Plain Ruby and Rails analysis
use the same CLI and do not load application code:

```sh
# Plain Ruby project
bundle exec activeimpact inspect lib/catalog.rb --json --summary
bundle exec activeimpact review --base origin/main --json --summary

# Rails application or API-only application
cd /path/to/rails-app
bundle exec activeimpact inspect app/services/orders/submit.rb --json --summary
bundle exec activeimpact impact --base origin/main --explain --json --summary
```

`review`, `plan`, `impact`, `inspect`, `audit` and `snapshot` are local
analysis. They do not execute project hooks or tests. `verify` is the command
that runs the selected RSpec files and any hooks you explicitly provide. Treat
that boundary as a trust decision: run `verify` only in a project whose code
and configured hooks you trust.

To upgrade an earlier alpha, update the explicit pin to the available
candidate and check the resolved version.

```sh
bundle update activeimpact
bundle exec activeimpact version
```

Component-root and cache-namespace discovery may expand the eligible spec
inventory and therefore the required verification scope. Save a new
architecture snapshot before later comparisons. Generate fresh verification
receipts under alpha.8 because the analyzer version, selected targets or suite
recommendation may have changed.
The earlier `activeimpact-source-groups-v1` grouping used by alpha.5 is
incompatible with alpha.6 comparisons. On rollback to alpha.5, regenerate
receipts and omit `--ci-report`. Alpha.5 cannot read schema 4 receipts.

The version 1 `.activeimpact.yml` policy needs no conversion. Codex hooks
remain opt-in and have no installation
or project-state migration step for CLI-only users. Adding the gem does not
install hooks or edit global configuration.
Alpha releases can change before 1.0, so keep the version constraint explicit.
The gemspec requires Ruby 3.2 or newer. GitHub Actions tests Ruby 3.4.13
and 4.0.10. Ruby 3.2 and 3.3 are outside the CI matrix. To
uninstall the gem, remove its Gemfile entry and run `bundle install`. If you
installed the optional Codex hooks, remove only their event entries and copied
scripts as described in
[Verify and uninstall](../examples/codex/README.md#verify-and-uninstall).

Run these commands from the project root, even if it is inside a larger Git repository.

```sh
report_dir="$(mktemp -d)"
bundle exec activeimpact scan lib
bundle exec activeimpact audit --output "$report_dir/audit"
bundle exec activeimpact snapshot --save "$report_dir/before.json"
bundle exec activeimpact inspect app/services/orders/submit.rb --json
bundle exec activeimpact plan --base origin/main
bundle exec activeimpact impact --base origin/main --json
bundle exec activeimpact impact --base origin/main --explain --format markdown
bundle exec activeimpact check-size --base origin/main --trusted-policy
bundle exec activeimpact verify --base origin/main --impact
```

Audit reports and saved snapshots stay in the selected directory until you
remove it. Receipts contain digests and execution statuses, not source text,
target paths, command output or environment values. Codex hook state is stored
in the operating system temporary directory with private permissions and
expires after 12 hours.

Use `activeimpact version` to print the version and `activeimpact COMMAND --help` for options.
