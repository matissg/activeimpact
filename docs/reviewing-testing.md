# Reviewing and testing changes

[Project README](../README.md) · [Guide index](README.md)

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

Size findings compare the same definition in the selected base and worktree.
For a class already at 160 body lines with a configured limit of 150, adding
one line produces `160 → 161 (+1)`, reports previous excess 10, allows 160 for
this change and requires removing one line. The action does not ask for cleanup
of the historical 10-line excess. An unchanged 160-line body is informational;
shrinking it to 159 is reported as an improvement, and shrinking it to 150
resolves the debt. A policy limit change is labeled separately from source
growth. Ambiguous duplicate or renamed definitions do not borrow an unmeasured
baseline size.

This is the structured finding excerpt for the 160-to-161 case:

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
        "evidence": {
          "kind": "class", "previous_size": 160, "current_size": 161,
          "signed_change": 1, "previous_limit": 150, "limit": 150,
          "allowed": 160, "previous_excess": 10, "existing_debt": true,
          "required_reduction": 1, "change_status": "growth_of_existing_debt"
        },
        "evidence_basis": "measured_definition_delta",
        "confidence": "high",
        "action": "Remove the added lines or reduce this definition to its allowed size."
      }
    ]
  }
}
```

Remove the added line or extract the new behavior, then rerun the same command.
Reducing the definition to 150 resolves the old debt and leaves only an
informational record:

```json
{"result":"clean","exit_code":0,"findings":{"total":1,"omitted":0,"examples":[{"code":"existing_size_debt","severity":"info","evidence":{"change_status":"resolved"}}]}}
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
relative location, evidence basis and confidence, a stable `next_check` key,
omitted counts and a full local worktree evidence reference. It stays within
4,096 encoded UTF-8 bytes. Instructions use allowlisted reason codes; paths
remain data and are never inserted into commands. This byte limit is a safety
bound, not an estimate of billed tokens. A summary keeps at most five finding
examples, including the leading blocker and a material scope gap when present.
Omitting details does not change severity counts, decisions, selected targets
or saved receipts. Omit `--summary` for all local findings. Ruby integrations
can pass a current verification assessment to `Presentation::Review`; a stale
receipt then requests only the verification required by the current recommendation.

Each actionable finding states its evidence basis and confidence. Size checks
compare measured definition sizes. Duplicate-body and dynamic-reference
findings compare available prior facts. When an unchanged file participates in
a duplicate group, the compact report says `no_comparable_baseline`; it does not
claim the relationship was introduced. Architecture snapshots retain each
group's maximum method, so decision deltas are labeled as matched only when
the maximum method's path and name agree in both snapshots. Other per-method
decision changes cannot be inferred from these compact snapshots.

Opt-in Codex SessionStart and one-correction adapters are available under
[`examples/codex`](../examples/codex/README.md). It stores a private, versioned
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

Alpha.6 writes receipt schema 4 and treats local CI reports as unauthenticated. Alpha.5
does not understand those additions. On rollback, generate a fresh receipt under
alpha.5 and omit `--ci-report`; the normal project test workflow does not depend
on imported report files.

## Read the plan and impact together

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

Discovery includes Ruby and spec files under owner-local `app/`, `lib/`, `spec/`
and `test/` namespaces named `cache`, `build` or `log`, including a nested Rails
app. Generated `tmp/cache`, hidden paths, vendor trees, fixtures and symlinks
remain excluded. Constant lookup respects lexical shadowing and explicit root
lookup with `::`. Caller-aware impact can resolve an implicit path such as
`Settings::LIMIT` supplied by a single included module before falling back to
the top-level name. Eager class-body reads respect statement order, and a
singleton class uses its own includes. Methods can run during class initialization,
and a guarded reopening may be skipped. Impact keeps plausible providers in
scope in both cases and asks for review when ownership remains unresolved.
Direct plans map changed paths to specs. When a relevant prefix is known and
the constant owner cannot be resolved, `impact` reports
`unresolved_constant_prefix` and marks analysis incomplete. Known callers remain
selected, and the recommendation may require manual review or the full suite.

`recommendation` is the authoritative overall advice in plan and impact JSON.
It has an `action` of `full_suite`, `selected_targets` or `manual_review` and
keeps all applicable `reason_codes`. `near_full` applies at 80% of 20 or more
eligible spec files. `shared_setup` applies when `verification_scope.recommend_full_suite`
is true. `no_targets` records an empty selection. `layout_incomplete`,
`unmapped_sources`, `unsupported_executable` and `analysis_incomplete` require
manual inventory or caller review.
Shared setup takes precedence over empty selection. A recommendation leaves the
selected files intact.

`verification_scope.changes` gives the evidence for changed setup, including
literal project files required by `.rspec`, conventional helpers, bundle files
and Rails setup. Explicit `./` paths resolve from the project root. Bare features
use the usual `lib/` and `spec/` load paths. Missing local requirements carry
their real changed path when Git supplies it. Competing matches, dynamic
options and custom load paths limit that inference. Ruby changes under an
owner-local `spec/factories/` recommend the full suite with `shared_setup`.
This includes adds, deletes and both sides of renames. Explicit local requires
take precedence. `spec/support/` changes alone are potential shared setup.

Full plan JSON includes `direct_targets`, `additional_targets`,
`selection_evidence` and `fallback_causes` alongside `targets` and `mappings`.
Evidence identifies the source, origin, matching rule and fallback directory.
Impact includes a predecessor map and full warnings, with `warning_scope`
distinguishing relevant, global and other diagnostics.

`impact --format markdown` provides a short static plan for a terminal or a CI
step summary. Use either `--format markdown` or `--json`; the CLI rejects both
at once. Existing `impact --json` and `verify --impact` remain supported.

### Component and package roots

ActiveImpact discovers marked roots under `components/`, `engines/`, `packages/`
and `packs/`, plus a Rails application nested under the Git root. A package root
can use `package.yml` or conventional `app/`, `lib/`, `spec/`, `test/`, `config/`
or `db/` paths. Root-level Rails and Ruby paths remain supported, and
`app/components/` remains the view-component tree. For example, with
`components/orders/package.yml` and a changed
`components/orders/app/services/total.rb`, `plan` selects the local
`components/orders/spec/services/total_spec.rb` convention. `impact` also adds
statically resolved callers in other roots. The summary's `project_roots`,
`code_roots`, `spec_roots` and `omissions` show what the analyzer considered.

Packwerk's `package.yml` is treated as bounded data. ActiveImpact does not
enforce Packwerk dependencies or execute package configuration. A package root
with its own Gemfile or gemspec requires independent verification. If any
selected spec belongs to such a root, `verify` exits 2 before running hooks
or RSpec. Its receipt retains the entire selection as skipped, including mixed
selections. Run each suite from its own root with its verified bundle and setup.
Unrecognized executable roots, ambiguous ownership, symlinks, excessive
discovery and malformed
manifests remain visible as inventory gaps. Use validated relative
`project_roots` in the trusted policy for a nonstandard layout.
Alpha.5 architecture snapshots used an older grouping contract and cannot prove
the expanded alpha.6 inventory. Alpha.7 can expand it further through
owner-local cache, build and log namespaces. Save a fresh snapshot with alpha.7
before later comparisons; historical snapshots are not upgraded by guessing
missing roots.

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

A receipt with `result: "passed"` records process success. For example,
`SPEC_OPTS="-e Price"` can run just the price example even when `--impact`
selected both price and cart. RSpec can exit 0 while the cart example never
starts. With a receipt, `verify` warns on stderr when a successful process
leaves selected execution unconfirmed. Clear filters and `--dry-run` and
rerun with a fresh receipt. Without a receipt, `verify` skips proof capture.

**Automation that requires proof must check `evidence` and require exit 0.**
The assessment checks both what ran and whether it covers the current change.
Since schema 2, this requires completed, non-dry execution and at least one passing
example for every selected target. Filtered, skipped, pending-only, uncovered,
interrupted or unavailable runs remain insufficient. Schema 1 receipts remain
readable, but they lack execution proof and cannot satisfy verification. Run
`verify --receipt NEW_PATH` to write schema 4. Choose a fresh path because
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
proof_dir="$(mktemp -d)"
bundle exec activeimpact verify --impact --base main --trusted-policy \
  --receipt "$proof_dir/check.json"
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
  --receipt "$proof_dir/check.json" --json
```

The command reuses `SpecPlan` and `Verification::Scope`; it preserves all
recommendation reason codes, including overlapping `shared_setup`, `near_full`,
`no_targets` and inventory gap reasons. Receipt schema 3 adds inventory gap
codes and schema 4 adds incomplete caller analysis. Schema 1 and 2 retain their
original reason set. A receipt must be complete, current, passing and match the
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

After upgrading ActiveImpact or changing inputs that affect mappings or targets,
run `verify` again with a fresh receipt, then assess it with `evidence` using the
same options. If a changed factory requires the full suite, a passing focused
receipt leaves `full_suite_required` open. Run the full suite through the
trusted host integration to supply that evidence.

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

When no trusted adapter is attached, a passing selected receipt still leaves
`full_suite_required` open. Run the project's full suite, record the revision,
inputs and result, and hand them to the reviewer for a manual decision. Rake
output and ordinary CI logs cannot satisfy the CLI evidence check.
