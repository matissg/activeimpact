# Contributing

[Project README](../README.md) · [Guide index](README.md)

## Development

### Ruby code organization

Use singular nouns for namespace segments, such as
`ActiveImpact::Integration` and `ActiveImpact::Command`. Command implementations
and require paths live under `command/`.

Use symbols for finite identifiers owned by Ruby code, including internal hash
keys and private decisions. Keep strings for text and data, and preserve public
Ruby results and wire formats. Validate external identifiers against an
allowlist before mapping them to symbols; never symbolize arbitrary input.

`ActiveImpact::Audit` owns source discovery, reference resolution and analytical
evidence. `ActiveImpact::Architecture` builds comparable architecture views
from that evidence. `ActiveImpact::Command` owns CLI parsing and output for all
CLI commands; `Command::Review` is the CLI adapter, distinct from the core
`ActiveImpact::Review` analysis. `ActiveImpact::Verification` owns spec inventory,
selection, scope, worktree identity, state storage and the runner.
`ActiveImpact::Presentation` formats plans and saved reports. Shared
`Definitions`, `Changes` and `SizeCheck` stay at the gem root. `PlanFormatter`
is shared by plan, impact and verify, so it lives under Presentation rather than
any one command.

Ruby callers can use `ActiveImpact::Audit.new(root).inspect_file(path)`.
`require "activeimpact/verification"` loads the executable runner class
`ActiveImpact::Verification`. `require "activeimpact/spec_plan"` provides the
alpha.3 constructor and serialization through the canonical
`ActiveImpact::Verification::SpecPlan`. The legacy audit report-writer require
path stays available.

Build locally with `bundle exec rake build`. See the
[Code of Conduct](../CODE_OF_CONDUCT.md) and the [MIT license](../LICENSE.txt).

The repository's full local check runs three isolated RSpec workers and then Standard Ruby:

```sh
bundle exec rake
```

Use `ACTIVEIMPACT_RSPEC_WORKERS=1 bundle exec rake` for the serial suite, or set
the value to `2` to compare with two workers, or `3` for the default worker count.
Invalid values fail with a message. Set `ACTIVEIMPACT_RSPEC_SEED=20261214` to
replay a seed. GitHub Actions sets one worker for each Ruby matrix job.

The pull request validator checks the impact summary before the mandatory
full suite. When only unsupported executables prevent complete analysis,
`index_complete` is true and `complete` stays false. CI reports the number of
unassessed paths and requires manual review. Inspect `unassessed_paths` in
full impact JSON. Additional warnings or gaps block this exception.

Full runs accept setup, ordering and display options in `.rspec`, `.rspec-local`
and `SPEC_OPTS`. They reject filters, dry runs and empty suites. Use
`bundle exec rake spec SPEC=spec/path_spec.rb` or
`SPEC_OPTS="-e Price" bundle exec rake spec` for focused work. These tasks run
serially and do not qualify the full suite.

The developer runner is not shipped in the gem.
`activeimpact verify` makes one RSpec invocation for shared-bundle targets.
If any target needs an independent bundle, it skips the entire selection
and exits 2.

Parallel workers read the current files in the checkout, including staged,
unstaged, untracked, renamed, and deleted paths. Each worker has its own home,
temporary directory, RSpec status file, and report. The runner checks the input
tree before and after the run. If it changed during execution, the result is
not a qualification of the newer tree. Do not edit files while a full parallel
run is in progress.

## Install a local candidate

Run this from the source checkout with its development bundle installed.
The local install needs the gem's runtime dependencies already available on
`gem env path`, including a compatible Prism 1.x. Check with `bundle check`
and `gem list prism`. The temporary gem home keeps the candidate separate
while RubyGems can still resolve those dependencies.

```sh
bundle exec rake build
candidate_gem="$PWD/pkg/activeimpact-0.1.0.alpha.8.gem"
candidate_home="$(mktemp -d)"
dependency_gems="$(gem env path)"
(
  export GEM_HOME="$candidate_home" GEM_PATH="$candidate_home:$dependency_gems"
  gem install --local --no-document "$candidate_gem"
  "$candidate_home/bin/activeimpact" version
)
```

For release checks, install the exact candidate into a clean consumer and run
the package integration spec; it verifies the loaded path and packaged hooks.

The offline, labeled regression corpus and paired performance profiles are documented in
`benchmark/README.md` in the source checkout. To audit a local project, run:
`bundle exec ruby -Ilib exe/activeimpact audit /path/to/app --json`. This returns
the complete per-file architecture report. The benchmark workflow compares the
same CLI audit, snapshot and impact operations across analyzer source roots.
