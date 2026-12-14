# ActiveImpact

ActiveImpact helps Ruby and Rails developers review a change before a refactor.
It parses source with Prism, maps changed files to RSpec examples and traces
references back to callers. Analysis runs locally without booting the application.
Only `verify` executes project hooks or tests. Run it on trusted project code.
Git-backed analysis relies on trusted repository metadata and configuration.

## Start here

Use Ruby 3.2 or newer. The gemspec declares Ruby `>= 3.2.0`. Analysis runs in
the target project's working directory. It does not boot Rails, need a sibling
checkout, write global configuration, or require a hosted account.

After alpha.5 is available from RubyGems, add the pinned release to the target
project's Gemfile:

```ruby
source "https://rubygems.org"

group :development, :test do
  gem "activeimpact", "= 0.1.0.alpha.5", require: false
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
development commands under [Development](#development).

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

To move from alpha.4, change the Gemfile constraint to alpha.5 and run:

```sh
bundle update activeimpact
bundle exec activeimpact version
```

The version 1 `.activeimpact.yml` policy needs no conversion. Existing alpha.4
architecture snapshots remain readable; comparisons report the analyzer
version change, so save a new snapshot when you need a baseline produced by the
same analyzer version. Alpha.5 Codex hooks are opt-in and have no installation
or project-state migration step for CLI-only users. Adding the gem does not
install hooks or edit global configuration.
Alpha releases can change before 1.0, so keep the version constraint explicit.
The gemspec declares Ruby 3.2 as its minimum; the configured CI matrix targets
Ruby 3.3.14, 3.4.13 and 4.0.10, so it does not include that minimum. To
uninstall the gem, remove its Gemfile entry and run `bundle install`. If you
installed the optional Codex hooks, remove only their event entries and copied
scripts as described in
[Verify and uninstall](examples/codex/README.md#verify-and-uninstall).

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

## Review a change

`plan`, `impact`, `check-size` and `verify` compare the working tree with the merge
base of HEAD and the selected ref. In order of precedence, ActiveImpact uses
`--base REF`, `ACTIVEIMPACT_BASE`, `origin/main`, `main`, then `HEAD`. With HEAD
only local changes are in scope. Use a specific ref for CI and fetch enough
history for Git to find the merge base. An invalid explicit base fails the check.

The comparison includes net committed, staged and unstaged changes plus
non-ignored untracked files. Renames include both paths for test selection.
Deleted sources still contribute to the plan. All paths are project-relative.

## Repository policy

An optional `.activeimpact.yml` configures size limits and the fixed advisory
level for uncertain references. Missing policy keeps the existing 15-line
method and 150-line type limits. Policy is safe YAML; it never loads Rails or
executes application code.

```yaml
version: 1
limits:
  method: 15
  type: 150
uncertain_references: advisory
```

With no file, `bundle exec activeimpact check-size` uses the defaults. To select
the example explicitly, run:

```sh
bundle exec activeimpact check-size --policy .activeimpact.yml
```

Version 1 accepts integer limits from 1 to 1000. Unknown fields, duplicate keys,
aliases, tags, unsupported versions, malformed values and files over 16 KiB
fail with fixed, actionable errors. Policy paths must be repository-relative
regular files without symlinks. `snapshot` remains independent of this policy.

For local commands, the worktree `.activeimpact.yml` is loaded automatically.
Defaults are overridden by the selected file, then by `--method-limit` and
`--type-limit`. `--policy PATH` selects another safe relative file. Use
`--trusted-policy` in CI with an explicitly trusted `--base REF`: ActiveImpact
reads the selected policy from that merge base, including when a pull request
changes or deletes the worktree file. If it is absent from the trusted base,
the defaults apply. Limit flags can tighten that trusted policy but cannot
loosen it. For example, a malformed local policy fails with a nonzero exit:

```yaml
version: 1
limits:
  method: "fifteen"
```

Running `bundle exec activeimpact check-size` with this malformed file exits
with an error naming `limits` and does not print the file contents.

`check-size` and `verify` accept `--policy PATH` and `--trusted-policy`.
The trusted mode is opt-in so existing flag behavior stays compatible.

## Review a change as structured findings

Use `review` as a read-only dry run for policy findings. It does not execute
the suggested tests, and there is no separate `--dry-run` option. Run the
policy review against an explicit base:

```sh
bundle exec activeimpact review --base origin/main --json
bundle exec activeimpact review --base origin/main --trusted-policy --json --summary
```

The report includes the resolved base and HEAD, whether static discovery was
complete, selected spec counts, the size comparison basis, and deterministically
ordered findings. `--summary` keeps five finding examples and reports the total,
omitted count, severity counts and highest severity. It does not change the
finding summary or result. The command reports suggested spec targets but does
not execute verification; `verification.executed` is always `false`.

Exit statuses are stable: `0` means no policy finding needs review, `2` means
advisory or incomplete evidence needs a person, `3` means a changed definition
grew beyond its allowed size, and `4` means the review could not be completed.
A clean review only describes this static policy check; run `verify` to execute
the selected specs. Existing oversized definitions are informational until they
grow. Possible duplicates, dynamic references and changed sources without a
mapped spec remain advisory. A `manual_review` recommendation asks a person to
choose suitable checks and does not change the command's exit status. Invalid
input and analysis errors exit `4` for `review`; the other commands return `1`
for invalid input or analysis failure. `verify` can also return hook or RSpec
process statuses.

With the default method limit, changing `Catalog#work` from 15 to 16 body lines
reports `size_growth` and status `3`. This is the relevant summary excerpt from
the alpha.5 CLI:

```json
{
  "result": "policy_failure",
  "exit_code": 3,
  "findings": {
    "total": 1,
    "omitted": 0,
    "examples": [
      {
        "code": "size_growth",
        "severity": "error",
        "location": {"path": "lib/catalog.rb", "line": 2, "definition": "Catalog#work"},
        "evidence": {"kind": "method", "lines": 16, "limit": 15, "allowed": 15},
        "action": "Reduce the changed definition to its configured limit before continuing."
      }
    ]
  }
}
```

Reduce the body to 15 lines and rerun the same command. The corrected report
has status `0` and an empty finding list:

```json
{"result":"clean","exit_code":0,"findings":{"total":0,"omitted":0,"examples":[]}}
```

A changed `Loader.load` that calls `Object.const_get(name)` without a mapped
spec produces advisory findings and a `manual_review` recommendation with
status `2`:

```json
{
  "result": "review_required",
  "exit_code": 2,
  "recommendation": {"action": "manual_review"},
  "findings": {
    "total": 2,
    "omitted": 0,
    "examples": [
      {"code": "unmapped_source", "severity": "advisory", "location": {"path": "lib/loader.rb"}},
      {"code": "dynamic_reference", "severity": "advisory", "location": {"path": "lib/loader.rb", "line": 3}}
    ]
  }
}
```

Inspect the code, replace unresolved dynamic dispatch with an explicit
reference where possible, and add or run an appropriate spec. In the example,
replacing `Object.const_get(name)` with an explicit `Catalog` reference removes
the dynamic finding; add a direct spec to map the source. Static analysis
cannot prove these paths, so review findings always need a person. Review never
runs the suggested tests. These JSON snippets are summary excerpts; use the
complete JSON report when you need all locations and evidence.

Review JSON also includes `corrective_feedback`: at most three stable actions
with a block, review or information decision, a fixed instruction, a structured
relative location, a stable `next_check` key, omitted counts and a full local
worktree evidence reference. Instructions use allowlisted reason codes; paths
remain data and are never inserted into commands. The UTF-8 output limit is a
safety bound, not an estimate of billed tokens. Ruby integrations can pass a
current O2 verification assessment to `Presentation::Review`; a stale receipt
then requests only the verification required by the current recommendation.

Opt-in Codex SessionStart and one-correction adapters are available under
[`examples/codex`](examples/codex/README.md). It stores a private, versioned
session baseline and recovers bounded pending actions after resume or compaction.
The Stop adapter scopes one continuation to a verified implementation turn and
requires current local review and receipt evidence. An Interrupt hook records
cancellation so Stop stays quiet after the user interrupts the task. Install the
adapters only in a trusted project and preserve the project's other hooks; they
do not change user-global Codex configuration.

### Working-tree identity

The review report's `worktree` object carries a versioned identity. Its
`content_digest` is portable across checkout paths, `inputs_digest` binds that
content to relative paths, deletions and executable bits, and `context_digest`
binds the base, HEAD, analyzer version, selected specs, verification options,
policy and hooks.
Project-local RSpec options, including an ignored `.rspec-local`, are inputs.
Files are hashed in 64 KiB chunks; the digest retains path and hash metadata,
not source contents.
`start_identity_digest` and `observed_identity_digest` identify the two review
observations. `status` is `current` only when both observations are complete and
match; changed inputs are `stale`, and incomplete discovery is `unknown`.

`verify` stores its start and finish observations outside the analyzed tree under
`$TMPDIR/activeimpact/verification/`, separated by hashed repository and
worktree identifiers. One owner-only record per worktree is replaced on a later
run and otherwise remains until temporary files are cleared. The state records
freshness only; it does not certify that a hook or test passed. Inputs that
change and return to their prior bytes entirely between observations cannot be
detected. Symlinked inputs are not followed and make the identity unknown.
Digests do not contain source bytes or grant trust by themselves. User-global
RSpec options and `SPEC_OPTS` are part of the execution environment and are
outside this worktree identity.

## Workflow for coding agents

Capture a complete architecture baseline before edits, including work already
present in the checkout. Keep the snapshot outside the project. Compare against
that same baseline after each meaningful increment; the Git base may include
older concurrent changes and neither comparison assigns authorship. Plans
include every difference between the selected base and worktree: committed,
staged, unstaged and non-ignored untracked changes. A snapshot is a structural
observation, not a source backup. For exact change attribution, start from a
clean worktree.

````markdown
<!-- AGENTS.md excerpt; adapt the inspection path to the task. -->
## Before substantial edits
- State the requested behavior, constraints and intended scope.
- Record `git status --short` and `git rev-parse HEAD`.
- Save the current architecture outside the repository:

  ```sh
  review_dir="$(mktemp -d)"
  starting_sha="$(git rev-parse HEAD)"
  bundle exec activeimpact snapshot --json --summary --save "$review_dir/before.json"
  ```

- Inspect the likely owner and its callers with `bundle exec activeimpact inspect app/services/orders/submit.rb --json --summary`.

## After a meaningful implementation increment
- Compare with the saved observation using `bundle exec activeimpact snapshot --compare "$review_dir/before.json" --json --summary`.
- Map direct targets with `bundle exec activeimpact plan --base "$starting_sha" --json --summary`.
- Trace caller paths with `bundle exec activeimpact impact --base "$starting_sha" --explain --json --summary`.
- Read `recommendation` and the evidence, then choose focused or broader verification. Omit `--summary` for all available evidence.

## Before reporting completion
- Run `bundle exec activeimpact verify --base "$starting_sha" --impact` in a trusted project.
- Repeat the snapshot comparison against the same `before.json` and review the full diff and remaining uncertainty.
````

The summary shows representative files and one shortest caller path for each
explained target. The saved baseline contains every comparable group and
relationship, including records omitted from the summary.

| Command | Result |
| --- | --- |
| `plan` | List changed files, runnable specs and unmapped sources. Add `--json` for per-path mappings. |
| `impact` | Extend the plan with transitive callers and their direct spec matches. Add `--json` for affected paths, reference locations and warnings. |
| `snapshot` | Show a bounded architecture overview, optionally compare it and save one complete baseline JSON file. |
| `check-size` | Check changed Ruby files under `app/` and `lib/`. New bodies allow 15 lines per method and 150 per class or module. Supports repository policy and trusted base policy. |
| `verify` | Check sizes, run the optional quality hook, prepare system specs if requested, then run one `bundle exec rspec` with the selected paths. Use `--impact` for caller-aware selection and the same policy options as `check-size`. Add `--receipt PATH` to save a versioned execution record. |
| `evidence` | Assess an existing receipt against current inputs and the plan recommendation. It does not execute hooks or specs. |

`impact` builds one current project index per invocation. It reads previous
versions of changed Ruby files in a single Git batch to find callers of renamed
or deleted constants. It follows current references, so removed call sites and
dynamic dispatch can be missing. Review unmapped files and test other affected
behavior separately.

Plans count unique selected and eligible spec files. Examples, runtime coverage
and execution results are separate. Direct targets include changed-path mappings
and their fallbacks. Additional targets come from reverse dependencies. Fallback
causes record raw matches and unique contributions. `overlap_count` counts
targets with multiple selection reasons. `--explain` shows representative
reasons and one deterministic shortest caller path. `--verbose` expands the
text or Markdown details. The graph provides static reference evidence.

### Read the plan and impact together

In this plain Ruby fixture, `lib/catalog.rb` changes, `lib/catalog_service.rb`
references `Catalog`, and each source has a matching spec under `spec/lib/`.
`plan` reports only the changed file's spec convention. `impact` adds the caller
path and the caller's spec:

```text
$ activeimpact plan --base 836cd5edfd1deb176d20baf4b50ba720711a5c72
RSpec plan · changed files only · no tests run
Base 836cd5edfd1deb176d20baf4b50ba720711a5c72 · 1 changed path
1 of 2 specs selected (50.0%)
0 changed specs · 1 further exact match · 0 fallback-only specs
Selected specs:
  spec/lib/catalog_spec.rb
...

$ activeimpact impact --base 836cd5edfd1deb176d20baf4b50ba720711a5c72
Change impact · static caller analysis · no tests run
Base 836cd5edfd1deb176d20baf4b50ba720711a5c72 · 1 changed path
1 changed path + 3 additional paths = 4 affected paths
1 direct spec + 1 additional spec = 2 of 2 specs (100.0%)
Caller analysis added 1 additional spec from 3 additional paths; 1 caller-linked spec was already selected.
spec/lib/catalog_service_spec.rb: additional target via lib/catalog_service.rb (exact spec convention).
  lib/catalog_service.rb:1 --call / Catalog→ lib/catalog.rb
...
```

The base hash and both examples come from the same fixture. A broad direct
selection shows one source-to-fallback mapping and how many selected target
paths are omitted. Review that directory's specs and any unmapped or unsupported
inputs; the fallback remains conservative when static callers cannot justify
excluding specs. Use `--verbose` for every fallback cause and path, or `--json`
for the structured evidence. A caller path is static evidence, not proof that a
spec executes the changed behavior.

`recommendation` is the authoritative overall advice in plan and impact JSON.
It has an `action` of `full_suite`, `selected_targets` or `manual_review` and
keeps all applicable `reason_codes`. `near_full` applies at 80% of 20 or more
eligible spec files. `shared_setup` applies when `verification_scope.recommend_full_suite`
is true. `no_targets` records an empty selection. Shared setup takes precedence
over empty selection. A recommendation leaves the selected files intact.

`verification_scope.changes` gives the evidence for changed setup, including
literal project files required by `.rspec`, conventional helpers, bundle files
and Rails setup. Explicit `./` paths resolve from the project root. Bare features
use the usual `lib/` and `spec/` load paths. Missing local requirements carry
their real changed path when Git supplies it. Competing matches, dynamic
options and custom load paths limit that inference. `spec/support/` changes
alone are potential shared setup.

Full plan JSON includes `direct_targets`, `additional_targets`,
`selection_evidence` and `fallback_causes` alongside `targets` and `mappings`.
Evidence identifies the source, origin, matching rule and fallback directory.
Impact includes a predecessor map and full warnings, with `warning_scope`
distinguishing relevant, global and other diagnostics.

`impact --format markdown` provides a short static plan for a terminal or a CI
step summary. Use either `--format markdown` or `--json`; the CLI rejects both
at once. Existing `impact --json` and `verify --impact` remain supported.

The active repository workflow keeps the read-only Ruby build matrix, including
its pull request impact summary, size policy check and full test task. The
trusted ActiveImpact review job is kept in
`examples/github-actions/activeimpact-trusted-review.yml` until the target base
contains a compatible `review --trusted-policy` command. The example checks out
the pull request source with full history and the analyzer and policy at the
exact base commit. Only that trusted checkout supplies the CLI and dependencies.
It validates the bounded report and prints counts, the test recommendation, and
allowlisted finding codes and severities; it never prints review paths. The job
has `contents: read`, uses no secrets, runs no pull request scripts, posts no
comments, and writes a bounded summary to the Actions step summary. Its bundle
paths use `runner.temp` at step scope, where GitHub Actions provides that
context. Fork pull requests use the same path.

Do not activate the example until the exact pull request base can run the
`review` command. When it is compatible, copy the example job into the active
workflow and replay its clean, advisory, size-blocker, malformed-report and
unavailable-tool cases before relying on its summary.

The example summary separates tool failures from policy outcomes, lists changed
scope and bounded finding examples, shows the recommended test scope and
omissions, and states that the suggested tests were not run by the static job.
Advisory findings remain non-blocking. Size policy failures and analyzer failures
fail the example job. After activation, require that job explicitly in branch
protection if its result should gate merges.

For a local review, run the current checkout's CLI with `review --base BASE_SHA
--trusted-policy --json --summary`. The local report includes paths; the Actions
summary intentionally omits them. Set `BASE_SHA` to a commit available locally.

### Size rules

Blank lines, comment-only lines and namespace-only module wrappers are excluded.
The checker measures body lines, including nested definitions. It groups by file,
kind and qualified name. Existing oversized definitions may stay level or shrink.
Git-detected renames retain their baseline. Pass `--method-limit N` and
`--type-limit N` to override the defaults. Invalid Ruby stops the check.

### Focused verification

From a trusted project with RSpec in its bundle, run the size check and the
specs selected for changed files and their callers. No hook scripts are required.

```sh
bundle exec activeimpact verify --impact
```

Omit `--impact` to select specs from changed files alone.

Existing changed `*_spec.rb` files run directly. Files under `spec/support`,
`spec/factories` and `spec/fixtures` are never targets. Controllers and views map
to requests, component sidecars map to components, and other `app/` directories
map to their counterparts in `spec/`. Library code can use `spec/lib/` or
`spec/`. Exact matches take precedence over directory fallbacks. `verify` prints the recommendation before execution, revalidates the selected
files after hooks and runs the same selected targets. An empty plan prints
`RSpec skipped`. A successful skip represents successful planning and any
requested quality hook. Run the full suite separately when the advice warrants it.

### Optional project hooks

The gem ships only the `activeimpact` executable. Your project must supply
any hook scripts. This example assumes your project has executable files at
`bin/quality` and `bin/prepare-test-assets`.

```sh
bundle exec activeimpact verify --impact \
  --quality bin/quality \
  --prepare bin/prepare-test-assets
```

Use either flag independently. Replace the example paths with your own or
omit the flags for scripts you don't have.

- `--quality PATH` runs after the size check passes, even if no specs match.
- `--prepare PATH` runs with `RAILS_ENV=test` before RSpec only when the
  selected targets include a path under `spec/system/`.

ActiveImpact runs each executable directly from the project root without shell
evaluation. Both receive the resolved `ACTIVEIMPACT_BASE`. A missing executable
or a nonzero exit status stops verification when the hook runs.

### Optional coverage

Add `--coverage` if your project's RSpec setup reads coverage environment
variables. This flag works independently of hooks. Your project supplies the
coverage tool and generates the report.

```sh
bundle exec activeimpact verify --impact --coverage
```

ActiveImpact sets `COVERAGE=1` and `COVERAGE_SNIPPETS=1` for RSpec. If all
targets belong to one of `spec/models`, `spec/components`, `spec/interactions` or
`spec/services`,
it sets `COVERAGE_ONLY` to a recursive absolute glob for the corresponding
`app/` directory. Otherwise it scopes the glob to the entire `app/` directory
if present.

### Verification receipts

Pass `--receipt PATH` to write a JSON record after verification. The destination
must be a new file in an existing directory outside the analyzed project. It is
published atomically with owner-only permissions; an existing destination is
never replaced. The record contains versioned worktree digests, the selected
target digest and count, the scope recommendation, the size result, hook and
RSpec process statuses, the overall result, and structured execution evidence
from the same RSpec subprocess. The execution evidence records per-target
defined, started, passed, failed and pending counts, digests of the selected
files, and whether RSpec ran in dry-run mode. It contains no target paths,
absolute paths, example text, command output or environment values.

Receipt schema 2 requires completed, non-dry execution and at least one passing
example for every selected target. Filtered, skipped, pending-only, uncovered,
interrupted or unavailable runs remain insufficient. Schema 1 receipts remain
readable, but they lack execution proof and cannot satisfy verification. Run
`verify --receipt NEW_PATH` to write schema 2; choose a fresh path because
existing receipts are never overwritten.

Execution proof is bounded to 4,096 selected specs and 65,536 bytes of selected
spec paths per RSpec invocation. Target digests travel through an owner-only
temporary manifest instead of an environment value. Per-run proof reads are
capped at 1 MiB, and receipt reads at 1 MiB plus 64 KiB of record metadata.
Above either selection bound, `verify` refuses to start RSpec and reports the
bound; reduce the change scope or use a full-suite result with trusted host
evidence.

Each hook and RSpec status is `passed`, `failed`, `interrupted` or `skipped`.
The overall result is `passed`, `failed`, `interrupted`, `stale`, `unknown` or
`skipped`. A failed quality or preparation hook prevents RSpec. An empty plan
records RSpec as skipped. If the selected inputs change during execution, the
receipt is stale and verify exits unsuccessfully.

```sh
bundle exec activeimpact verify --impact --base main --trusted-policy \
  --receipt /tmp/activeimpact-verify.json
```

CLI success returns exit status `0`; invalid input and analysis errors return
`1`. `verify` propagates a failing hook or RSpec process status. Recommendations
do not change the exit status or run the full suite. A stale selected worktree
returns `1`. Quality scripts,
system-spec preparation and coverage tooling are supplied by the host project.

### Assessing verification evidence

Use `evidence` after a change to check whether a saved receipt still covers the
current revision, inputs, target set, policy and recommendation:

```sh
bundle exec activeimpact evidence --impact --base main --trusted-policy \
  --receipt /tmp/activeimpact-verify.json --json
```

The command reuses `SpecPlan` and `Verification::Scope`; it preserves all
recommendation reason codes, including overlapping `shared_setup`, `near_full`
and `no_targets`. A receipt must be complete, current, passing and match the
current base, head, worktree inputs, selected target digest, size limits,
recommendation and verification context. Use the same `--impact`, `--quality`,
`--prepare`, and `--coverage` options used by `verify` when matching its receipt;
`evidence` uses hook paths only to compare fingerprints and never executes them.
Malformed, stale, unrelated or conflicting receipts are rejected. Missing,
legacy, dry-run, filtered or incomplete execution proof is insufficient and
cannot trigger a confirmed test failure. Evidence exits `0` when satisfied, `2`
when verification or manual review remains, and `3` when supplied evidence is
rejected. It never starts a configured shell command or launches a broader
suite.

| Recommendation | Evidence that can satisfy it | When evidence is missing |
| --- | --- | --- |
| `selected_targets` | A matching passing local receipt for the exact selected targets, or a complete trusted full-suite result. | Run the selected targets. Unsupported paths remain visible and require review when only selected targets ran. |
| `full_suite` | A complete full-suite result from an explicitly supplied `Verification::TrustedHostAdapter`. A local `verify` receipt records its selected run but cannot stand in for the broader suite. | Run the full suite through the host integration. |
| `manual_review` | Test evidence does not replace review when the plan has no targets. | Review the changed paths and choose appropriate checks. |

Unmapped source paths remain visible and require review even when tests pass.
Unsupported paths are also returned so callers can decide what the test plan
does not cover. Full-suite evidence is trusted only when its base, head, input
and content digests, analyzer version and eligible-spec count match the current
request.

Host integrations implement `Verification::TrustedHostAdapter#evidence_for`
and return a `Verification::HostEvidence` record. ActiveImpact passes an
immutable request with the required suite (`"full"`), revisions, input
digests, analyzer version, eligible spec count and selected-target digest.
Only an adapter object explicitly passed to the Ruby evidence API is trusted;
the CLI has no shell or adapter configuration option. A complete host result
can cover a selected subset, but a failed full run conflicts with a passing
selected receipt for the same inputs.

## Architecture over time

`audit` works with no Git metadata and does not boot Rails. Its normal summary
shows version, available Git provenance, discovery completeness, project totals,
warning counts and a few review leads. When comparing, newly observed changes
appear before unchanged project-wide leads. `summary.md` includes the full
source-group table and investigation locations; `audit.json` retains the full
graph and diagnostics. Both are versioned structured results. Saving an audit
also writes a compact, versioned
`architecture.json` snapshot intended for version control or CI artifacts. It
contains project-relative group metrics, distinct static and dynamic
cross-group relationships, test relationship counts, duplicate and reachability
summaries, warning counts, completeness and optional revision/cleanliness
provenance. Each group also records the highest-decision method's relative path,
name, line and counts so a changed maximum can identify both its prior and
current method. `snapshot_kind` marks the observation as structurally complete;
`observation_counts` lets the reader reject accidentally truncated projections.
The separate `complete` flag describes source discovery, not snapshot size.
The snapshot contains no source bodies, absolute project path or full edge graph.
Computed method owners use a `<dynamic>` label. Check the file and line to
distinguish methods with the same label.

The JSON contract is identified by `schema_version`, `analyzer_version`,
`scope`, `grouping` and `metrics_version`; unsupported schema, scope, grouping
or metric identifiers are rejected before report output. `complete` and
`warnings` qualify the measurements. Top-level `totals` describe the indexed
project; `groups` hold per-group measures and `parent_totals` hold overlapping
rollups. `relationships` are distinct production links with `from`, `to` and
`evidence` (`static` or `dynamic`); `test_relationships` stay separate.
`duplicates` and `reachability` retain counts and a few duplicate examples.
`review_leads` point to current locations for investigating dependencies and
high-decision methods. `provenance` records a repository revision and clean,
dirty or unknown worktree state when Git can provide it. Metric units are
documented below; identifiers change when that contract changes.

```sh
bundle exec activeimpact audit --output reports/before
# After making a change, write a fresh output directory.
bundle exec activeimpact audit --compare reports/before/architecture.json --output reports/after
```

The comparison reports added, removed and continuing groups, before/after
values, signed deltas and percentages only when the baseline is nonzero. It
shows warning-count changes by kind, calls out changed dependency relationships
and derives a current example file from the live graph. Both ends of an added
or removed production relationship are marked changed, even when size and
method metrics stay flat. Structured comparisons include deltas for the four
existing file-level reachability counts. Missing groups are
described as added or removed; they are not treated as zero-valued continuing
groups. When either snapshot is
incomplete, lower counts cannot be read as improvement. Analyzer versions may
change while a compatible metric schema remains comparable. A malformed or
incompatible explicit snapshot fails before report output is created. Snapshots
compare two observations; they do not infer history, intent or a forecast.

Project totals count each indexed file once. Application and library totals
cover Ruby source; tests, templates, configuration, migrations and other
inputs are shown separately. `tests` is the aggregate `spec/` and `test/` input;
`specs` counts `*_spec.rb`, while `test_support` counts other indexed `spec/`
files and conventional `test/support` and `test/fixtures` files. These are
overlays on the aggregate. Group physical lines count file lines, while method
lines are body lines. Audit JSON and `inventory.tsv` include distinct production
caller files, production dependency files and incoming test-reference files.
Per-group dependency counts are unique directed source-group relationships,
with self-links and repeated call sites removed. Test references and dynamic
references remain separate. Parent totals overlap their child groups and are
never added to project totals. Reachability,
duplicates and missing-reference classifications remain review signals, not
debt scores or evidence that code can safely be removed. The default method
body threshold is 15 lines.

Grouping uses the existing top-level source areas (`app/<area>`, `lib`,
`config`, `db`, `spec`, `test`, and other indexed inputs) and preserves
`app/interactions/<domain>` as a nested group. This works with regular Rails
applications, Rails API-only applications, and Ruby projects organized under
`lib/`; Rails views are optional. API-only projects can use conventional
`app/services` groups and `ActionController::API` controllers without any
special configuration in the gem. This follows the documented [Rails API-only
application setup](https://guides.rubyonrails.org/api_app.html); analysis also
uses the source files and conventions described by the
[Rails API reference](https://api.rubyonrails.org/).
Analysis is based on indexed source and literal framework conventions, not a
Rails boot.

### Compact snapshots

`snapshot [ROOT]` prints a bounded overview with the analyzer version,
provenance, completeness, relevant totals, ranked leads and warning kinds.
During comparison it prints changed groups and relationships before current
hotspots. Use `--json` for one JSON value with the complete `snapshot` and an
optional `comparison`.

`--save PATH` writes only the comparable architecture snapshot, without the
detail report tree. It writes to a new path atomically and refuses to replace an
existing file. The default text overview stays bounded; `--json --save` also
prints the full snapshot. Add `--summary` to bound stdout while saving the
same complete baseline. Keep the baseline outside the analyzed project.

`--compare PATH` accepts either a snapshot saved by this command or
`architecture.json` from `audit --output DIR`. The two formats are
interchangeable. Invalid or truncated inputs, summary views, a missing baseline
and a save path that collides with its comparison input fail before writing. Audit remains the
full exploration command; `audit --compare PATH --output DIR` saves the graph,
diagnostics and per-group reports with the same comparison.

### Bounded JSON

Use `--json --summary` with `snapshot`, `inspect`, `plan` or `impact`.
The object has `view: "summary"`, `schema_version: 1` and a `command` field.
Displayed lists expose `total`, `omitted` and `examples` with up to five rows.
Reference locations and explained caller paths show up to eight links each.
Displayed strings are capped at 240 characters. Diagnostic examples retain
kind and location. Use full JSON for diagnostic messages and literal details.
Discovery completeness describes analysis scope independently of display limits.

The plan and impact target examples retain selection reasons. With
`impact --explain --json --summary`, a representative caller path retains
dynamic and historical markers and reports omitted links. Counts and
`recommendation` match full JSON. Summaries leave verification untouched.
`--summary` requires `--json` and conflicts with `--verbose` and human formats.

## Inspect a project

`scan [PATH]` lists Ruby files by descending physical line count with declaration
counts, including nested types and singleton methods. It accepts a file or
directory and defaults to the current directory. The Ruby API is
`ActiveImpact.scan(path)`. Invalid input or a parse error prevents partial output.

An explicitly supplied directory establishes the analyzed root at its real
location. A directly supplied Ruby file must be regular and cannot itself be
a symlink. Discovery skips symlinked files and directories below the root,
including a symlinked `spec/`. If a directory in scope cannot be enumerated,
the command fails before reporting totals or saving a baseline.
Inspection accepts project-relative paths and
absolute paths within the canonical root. Analyze a stable worktree for
consistent results across planning and verification.

`audit [ROOT]` prints a short summary, including architecture leads, incomplete
files and warning counts. Add `--verbose` to print every warning and file
classification, or `--json` for the full graph and method metrics. Use
`--compare architecture.json` to compare a prior compatible snapshot in text,
JSON or saved reports. With `--output DIR`, a fresh report directory contains
`audit.json`, `architecture.json`, `summary.md` and four detail reports for
each source group. Interaction domains share the same index. Existing output
directories are never overwritten. JSON output remains machine-readable.

| Report | What to look for |
| --- | --- |
| `inventory.tsv` | File sizes, declared constants, method counts and possible side effects |
| `usage.tsv` | Incoming references with source paths, line numbers and evidence kinds |
| `structural.md` | Methods ranked by decisions and body size |
| `reachability.md` | File-level reachability and evidence that needs manual review |

The audit inspects Ruby, Rake and ERB under `app`, `lib`, `config`, `db`, `spec`
and `test`, Ruby scripts in `bin` and `exe`, and literal job classes in
`config/recurring.yml`. It skips assets, JavaScript and fixture trees. Haml and
Slim files are inventoried with an incomplete flag. Syntax and read failures
also set `complete` to false. Check warnings even when parsing completed.

A reachable file has a static path from a recognized entry point. Rails routes
support literal namespaces, module scopes, controller overrides, common singular
resources and explicit Devise controller mappings. ERB runs through the parser
in a rendering scope so layouts can use `yield`. The graph distinguishes partials,
templates, literal controller and mailer layouts, and component sidecars.
Devise views and Rake task files without stronger evidence are marked as framework
conventions.

Literal constant lookups, `self.class::Name` in instance methods and
`described_class::Name` in RSpec groups can produce dynamic edges. These count
toward change impact and spec selection but cannot establish static reachability.
Unresolved contextual names are reported for review. The analysis does not boot
Rails. Runtime dispatch, inherited constants, irregular inflections and dynamically
built routes or templates can escape discovery. File-level reachability does not
prove which methods ran or which effects occurred.

Decision counts include conditionals, loops, case arms, rescue clauses,
short-circuit operators and safe navigation. Duplicate groups identify matching
body text of at least three counted lines outside tests. Both are review aids.

**Always check real callers before removing code.** A spec-only match, dynamic
lookup or `no_reference_in_scope` result is inconclusive. Check callbacks,
framework conventions, queues, configuration and stored names. ActiveImpact
never deletes or rewrites the code it analyzes.

`inspect PATH` reuses one current index and graph without requiring Git history
or writing a report. It reports constants, classification, incoming production
callers and test references, outgoing dependencies with locations and evidence,
spec convention matches, local warnings and methods ranked by decisions and
body lines. Text output is bounded; `--json` retains the structured evidence.
Directories, missing, excluded, unsupported, unsafe and out-of-root paths are
rejected. Inspected files are never loaded or executed.

```sh
# Plain Ruby
bundle exec activeimpact inspect lib/catalog.rb

# Rails application or API-only application
bundle exec activeimpact inspect app/services/orders/submit.rb --json
```

The first example uses a generic library file; the second works whether or not
the Rails project has views.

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

Run `bundle exec rake` for RSpec and Standard Ruby. Build locally with
`bundle exec rake build`. See [contributing expectations](CODE_OF_CONDUCT.md)
and the [MIT license](LICENSE.txt).

For an opt-in two-worker full RSpec run, use
`ruby bin/agent/parallel_rspec.rb [--seed N]`. It requires a clean committed
tree, creates two isolated temporary worktrees, and removes them on completion.
New spec files are discovered automatically and receive a default timing weight
until the timing manifest is refreshed. `bundle exec rake` remains the serial
full-suite and Standard Ruby check; `activeimpact verify` continues to run its
selected RSpec targets in one process. The parallel runner is not part of CI.

For the offline, labeled regression corpus and paired performance profiles, see
[the benchmark README](benchmark/README.md). To audit a local project, run the JSON audit command:
`bundle exec ruby -Ilib exe/activeimpact audit /path/to/app --json`. This returns
the complete per-file architecture report. The benchmark workflow compares the
same CLI audit, snapshot and impact operations across analyzer source roots.
