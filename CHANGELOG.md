# Changelog

## 0.1.0.alpha.8 (local candidate)

- Include callers that use an implicit constant path supplied by a single statically resolved mixin. Lexical shadows and explicit root lookup still apply. Relevant uncertain owners require review.
- Respect include order for eager constant reads and use the singleton class's own includes. Keep reachable providers in scope when a method can run before an include or a guarded class reopening can be skipped.
- Treat changed Ruby files under an owner-local `spec/factories/` as shared setup. Plan and impact recommend the full suite while retaining their selected spec paths.
- Generate fresh verification receipts after upgrading. A passing focused receipt for a factory change leaves the full-suite obligation open.

## 0.1.0.alpha.7 (local candidate; registry availability unconfirmed)

- Discover Ruby and spec files under owner-local `app/`, `lib/`, `spec/` and `test/` namespaces named `cache`, `build` or `log`, while keeping generated output, fixtures and symlinks excluded.
- Resolve qualified constant references within the winning lexical namespace, including constants supplied by a statically resolved mixin. Relevant unresolved prefixes still require review.
- Bind receipts to the expanded inventory and retain the existing stale-evidence checks when the eligible spec set changes.

## 0.1.0.alpha.6 (local candidate; registry availability unconfirmed)

- Discover marked component, engine, package and nested Rails roots, preserve root-relative file identity, and follow statically resolved callers across supported roots.
- Keep missing roots, unmapped sources and uncertain ownership visible in review and verification evidence; bind receipts to the expanded inventory.
- Import bounded offline provider status, JUnit XML and SimpleCov resultset evidence without authenticating local artifacts or changing the trusted-host boundary.
- Compare previous and current definition sizes and give proportionate advice for added lines, existing debt, improvements and changed limits.
- Add evidence basis and confidence to review findings, retain blockers and scope gaps in summaries, and bound corrective feedback by encoded bytes.

## 0.1.0.alpha.5 (unreleased)

- Direct Ruby importers must switch `activeimpact/commands/` to `activeimpact/command/` and `ActiveImpact::Commands` to `ActiveImpact::Command` for audit, inspect and snapshot. CLI names are unchanged.
- Distinguish direct plans from caller-aware impact and show which specs the caller analysis adds.
- Warn when RSpec exits successfully but a requested receipt cannot confirm execution of the selected specs.
- Reject filters, dry runs and empty suites during full contributor checks. Focused Rake tasks remain serial.
- Assess verification receipts against current worktree inputs, plan recommendations and size policy.
- Require explicit trusted host evidence for broader full-suite coverage and preserve unmapped-source review requirements.
- Format deterministic, bounded corrective actions from review findings and required verification evidence.
- Add an opt-in, versioned Codex SessionStart adapter with private baseline recovery.
- Add one bounded, verified Codex continuation with durable cancellation, approval-request suppression and human handoff.
- Document registry installation, alpha.4 migration, local review and evidence retention; add a typed CLI entry point.

## 0.1.0.alpha.4

- Add a versioned architecture snapshot and side-by-side comparison of source groups, relationships, methods, reachability and discovery quality.
- Add `inspect` for bounded file-level caller, dependency, spec-convention and uncertainty evidence without Git history.
- Explain direct and reverse-dependency spec selection, scope warnings to affected paths, report broad-selection and shared-setup advisories, and add Markdown impact plans.
- Support ordinary Rails applications, Rails API-only applications and Ruby projects organized under `lib/`; analysis remains static and does not boot Rails.
- Share verification advice across formats and preserve missing or renamed RSpec setup evidence, including when verification skips RSpec.
- Preserve historical constant ownership and distinct incoming and outgoing relationship changes, even when group size stays flat.
- Add opt-in bounded JSON for snapshot, inspect, plan and impact while keeping a complete comparable baseline on disk.
- Exclude linked and non-regular project files from discovery and revalidate RSpec targets after preparation.
- Restore the existing Ruby verification and spec-plan imports and ordinary object inspection.

## 0.1.0.alpha.3

- Summarize audits by default, including when saving reports. Use `--verbose` for the previous full listing.
- Parse ERB layouts with `yield`, preserve line numbers and report unclosed tags.
- Track namespaced constant lookups, qualified assignments, instance `self.class` and RSpec `described_class` references.
- Follow scoped routes and explicit Devise mappings. Separate templates from partials and link layouts and directory sidecars.
- Keep unresolved lookups visible and classify conventional task and Devise view files separately.

## 0.1.0.alpha.2

- Add Git-aware size checks, focused RSpec plans and verification with optional project hooks.
- Trace changed and removed Ruby constants to callers and related specs.
- Build one shared source index for Rails reference analysis, method metrics, duplicate detection and optional JSON, Markdown and TSV reports.
- Separate incomplete discovery, dynamic lookup and test-only evidence for manual review.

## 0.1.0.alpha.1

- Add a read-only Ruby file inventory with physical line counts and counts of class, module and method definitions.
