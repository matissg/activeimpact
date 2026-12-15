# ActiveImpact engineering agreements

## Mandatory Ponytail Ultra

Before design, implementation, dependency selection, testing or
refactoring, load $ponytail:ponytail ultra and apply Ultra throughout
the task, regardless of the session's default mode.

For substantial refactoring, run $ponytail:ponytail-audit first.

## Namespace naming

- Use singular nouns for new namespace modules and path segments under
  `lib/activeimpact`, such as `ActiveImpact::Command` and
  `ActiveImpact::Integration`.
- Keep CLI command classes under `ActiveImpact::Command` and `command/` paths.
  Remove obsolete plural command namespaces and require trees during migrations;
  add compatibility aliases only for a named, active consumer.

## Ruby values

Use symbols for Ruby-owned, finite identifiers. Prefer symbol keys in internal
hashes, keyword arguments, and symbols for private states, events, modes,
severities, reasons and decisions. Use strings for text and data, including
paths, class names discovered in source, versions, digests, URLs and messages.
Preserve external formats and existing public Ruby contracts. Keep JSON, YAML,
CLI, environment, Git, RSpec and Codex protocol values in their native forms at
the boundary. Validate external values against a finite allowlist before
mapping them to internal symbols. Serialize once at the output boundary. Never
blindly symbolize arbitrary input. Avoid mixed string/symbol lookups and
repeated conversions in the same internal flow.

For example, private decision data can be `{status: :rejected,
reason: :stale_receipt}`. Existing public Ruby results that promise
`"rejected"` must still return strings. JSON must continue to contain the
documented strings. A private hash indexed by filenames or other data still
needs string keys.

## Engineering principles

- Build the smallest complete implementation.
- Challenge unnecessary scope before writing code.
- Prefer deletion, reuse, Ruby's standard library and existing dependencies.
- Maintain one authoritative implementation of each analysis rule.
- Keep analysis independent of presentation.
- Parse each source file once per current project index.
- Avoid unnecessary abstractions and speculative extension points.
- Keep the gem application-independent.
- Never introduce customer-specific rules or benchmark-specific shortcuts.
- Preserve correctness, compatibility and diagnostic evidence.

## Self-development loop

- Record the release base and keep the first checkout snapshot outside this tree.
- Trace each story with the checkout CLI (`bundle exec ruby -Ilib exe/activeimpact`) before editing.
- Against the story start, run `plan`, `impact --explain --json --summary` and `check-size`; compare the saved snapshot after each coherent edit.
- Read completeness, warnings and recommendation fields. Treat no-targets and missing references as unknown; a failed CLI needs independent reproduction before a result can be claimed.
- Run selected targets when the plan supports them; run `bundle exec rake` for a full-suite recommendation and before completing each story.
- In CI, pass an explicit trusted base and `--trusted-policy` to size enforcement so pull-request policy edits cannot relax the base rules.
- Keep generated evidence private, commit one coherent story at a time and review the complete release diff before qualification.

## Verification

- Add focused regression tests for changed behavior.
- Run `bundle exec rake` for the full suite with three isolated workers, followed by Standard Ruby.
- Use `ACTIVEIMPACT_RSPEC_WORKERS=1 bundle exec rake` for the serial suite. `2` and `3` select that many workers. `bundle exec rake spec SPEC=...` keeps focused runs serial.
- GitHub Actions sets `ACTIVEIMPACT_RSPEC_WORKERS=1`; local parallel results do not replace the hosted matrix.
- Run ActiveImpact's own Ruby size checks.
- Benchmark changes affecting analysis performance.
- Inspect the packaged gem before release.

## Mandatory final review

Run $ponytail:ponytail-review against the complete task diff.

Resolve confirmed Must fix and Should fix findings.
Rerun affected checks after corrections.

Report implementation size, removed duplication, performance changes,
verification results and remaining limitations.

If Ponytail is unavailable, disclose that limitation and apply the same
engineering and review standards manually.
