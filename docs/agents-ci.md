# Agents and CI

[Project README](../README.md) · [Guide index](README.md)

For command behavior and receipts, see [Reviewing and testing](reviewing-testing.md).
For summary JSON fields, see [Bounded JSON](architecture-reference.md#bounded-json).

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

The active repository workflow keeps the read-only Ruby build matrix, including
its pull request impact summary, size policy check and full test task. The
trusted ActiveImpact review job is kept in
[`examples/github-actions/activeimpact-trusted-review.yml`](../examples/github-actions/activeimpact-trusted-review.yml) until the target base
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
