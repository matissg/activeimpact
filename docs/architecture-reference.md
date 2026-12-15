# Architecture and reference

[Project README](../README.md) · [Guide index](README.md)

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
