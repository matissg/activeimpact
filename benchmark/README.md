# Offline regression corpus

Run the deterministic O4.1 corpus from the repository root:

```sh
bundle exec ruby -Ilib benchmark/regression.rb
```

It uses the checked-in, independently labeled cases in `fixtures/cases.json` and
the repository's bundled RSpec. Git baselines and equivalent selected/full
copies are created under the system temporary directory and removed at exit.
No network, Rails install, customer project, or machine-specific path is used.
The fixed seed `20261213` sets case execution order.

The plain Ruby and Rails-shaped fixtures cover callers, nested constants, nested
project roots, views, routes, shared helpers, deleted and renamed classes,
dynamic dispatch, unrelated files, clean runs, high-fan-out callers and a
missing nested-constant prefix with a true exact caller. The prefix case has a
held-out variation under a nested project root. The Rails-shaped fixture uses
ERB and Rails directory conventions with RSpec only, so it remains offline.
The behavior-preserving source edit is labeled clean so its selected tests count
as unnecessary selections.

The JSON report lists the full-suite failure identities beside selected-run
failures and separates each known failure as `caught`, `escalated` (full suite),
`manual` (human review) or `missed`. Case outcomes separately count clean,
skipped, invalid, escalated and manual cases. A malformed or inconsistent run
aborts the corpus; successful reports record `invalid_runs: 0`. Clean cases with
selected specs count as `clean`. A label-based over-selection count compares
selected paths with the case's independent `relevant_specs` labels; a passing
extra spec alone does not establish that its selection was unnecessary. The
report includes selected spec share, full-suite escalations, over-selection
labels, unmapped or unsupported paths, and explicit numerators and denominators. Ratios
are `null` when their denominator is zero. Deliberately
empty selections calibrate false-negative detection and prove that the
high-risk gate blocks promotion; calibration runs are reported separately and
do not contaminate corpus metrics. The promotion gate blocks on any unexplained
miss in a high-risk case, and the benchmark exits nonzero when that gate is
blocked.

The hidden dynamic fixture builds a constant name from literal strings with
`Array#join` and passes it through a local variable to `Object.const_get`.
ActiveImpact resolves this bounded expression without running project code and
selects the registry integration spec. Its high-risk variant adds a weak direct
spec that still passes after the mutation; the integration spec remains
selected and catches the failure. Unsupported or uncertain dynamic expressions
remain warnings for review. The nested constant and deleted-class cases also
exercise reverse dependency selection. These measurements describe only this
small public corpus; they do not establish general recall or authorize
automatic enforcement by themselves.

See [the paired workflow evaluation protocol](evaluation/README.md) for the
opt-in, offline O4.2 summarizer and synthetic-only study fixture.

## Performance profiles

Run the same CLI audit, snapshot and impact operations against the reference
and candidate. The candidate also profiles review and Codex session startup
on fixed Git fixtures:

```sh
bundle exec ruby benchmark/performance.rb \
  --reference /path/to/alpha4-source \
  --candidate /path/to/candidate-source \
  --fixture small=/path/to/small \
  --fixture large=/path/to/large \
  --fixture nested=/path/to/nested/apps/admin \
  --fixture high-fanout=/path/to/high-fanout \
  --repetitions 20 --warmup 2 \
  > /private/path/performance.json
```

The fixture roots must be initialized Git worktrees with one tracked source
edit after the initial commit. The performance report records a digest
of each analyzer's `lib/` files and of every input fixture before and after each
profile. The large fixture should be a `git archive` of the same pinned source
revision for every analyzer version; the small and nested fixtures can be
copies of the committed Ruby and nested-app fixtures. Commit each copied tree
before applying the same fixed comment-only edit to an existing Ruby file.

For the O4.3 dataset, use release-work start `893bd6ee24a241ea8f2ddb325420822ea158f275`
as the large fixture source, then initialize the three temporary repositories
and apply fixed changes:

```sh
set -euo pipefail
workspace="$(mktemp -d "${TMPDIR:-/tmp}/activeimpact-perf.XXXXXXXX")"
mkdir -p "$workspace/small" "$workspace/nested" "$workspace/large"
cp -R benchmark/fixtures/ruby/. "$workspace/small/"
cp -R benchmark/fixtures/nested/. "$workspace/nested/"
git archive 893bd6ee24a241ea8f2ddb325420822ea158f275 | tar -x -C "$workspace/large"

for fixture in small nested large; do
  git -C "$workspace/$fixture" init -q
  git -C "$workspace/$fixture" add -A
  git -C "$workspace/$fixture" -c user.name="ActiveImpact Benchmark" \
    -c user.email=benchmark@example.invalid commit -qm baseline
done

printf '\n# fixed O4.3 benchmark input\n' >> "$workspace/small/lib/commerce/total.rb"
printf '\n# fixed O4.3 benchmark input\n' >> "$workspace/nested/apps/admin/lib/admin/user.rb"
printf '\n# fixed O4.3 benchmark input\n' >> "$workspace/large/lib/activeimpact/version.rb"
```

With that layout, pass `$workspace/nested/apps/admin` as the nested fixture
root. Keep the results file outside the checkout.

Each worker invokes the analyzer CLI from the requested source root, using the
same bundle, fixture, machine and command options. Reference and candidate rows
cover audit, snapshot and impact; review and session startup remain candidate
profiles. Each signature covers the complete JSON output and compares normalized
semantics, including completeness, warnings, findings and targets.
Only version and timing metadata at documented locations is ignored. Every
operation must return a complete result, and all samples must have the same
normalized signature.

Cold samples use a fresh Ruby process per repetition. Warm samples use one
process after the stated unmeasured warm-ups. Both include `GC.start` before
each measured call. The report separates in-process command time from full
child-process wall time, records nearest-rank p95, output bytes, Prism parse
calls, Git `Open3` and `system` calls, and child peak RSS when Python's standard
`resource` module is available. RSS is the operating system high-water mark;
otherwise it is `null`. The process wall time includes Ruby and Bundler startup.
The results are local measurements, not general performance guarantees.

Keep the generated JSON outside version control. The synthetic timing fixtures
do not establish performance on a customer application.

### Alpha.5 paired CLI comparison

The full run used 20 measured samples after two warm-ups on Ruby 3.4.9,
Bundler 4.0.10, Darwin 27.0.0 arm64. Values are reference / candidate; times
are milliseconds and median (p95), output is median bytes, and RSS is the
maximum child high-water mark. The final cell is parse calls / Git calls per
source.

| Fixture / operation | Exact match | Cold process ms | Cold analysis ms | Warm analysis ms | Startup ms | Output bytes | Peak RSS MB | Parses / Git calls |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Small / audit | intentional change | 174.7 (189.8) / 174.6 (179.5) | 35.9 (45.7) / 36.1 (37.2) | 21.0 (28.9) / 20.8 (21.2) | 138.8 (145.3) / 138.3 (140.6) | 8208 / 8156 | 36.5 / 36.5 | 13/2 / 13/2 |
| Small / snapshot | intentional change | 168.3 (171.8) / 169.4 (180.2) | 30.6 (31.5) / 31.1 (34.1) | 20.8 (22.1) / 20.6 (20.8) | 137.9 (141.2) / 137.9 (148.6) | 2003 / 1971 | 35.4 / 35.5 | 13/2 / 13/2 |
| Small / impact | intentional change | 200.2 (209.2) / 207.1 (211.3) | 62.4 (66.7) / 68.9 (72.4) | 49.0 (51.8) / 49.1 (52.3) | 137.9 (142.7) / 138.0 (140.0) | 3824 / 3677 | 35.8 / 36.9 | 14/5 / 14/5 |
| Nested / audit | yes | 173.2 (182.9) / 172.8 (176.9) | 33.9 (37.5) / 33.8 (34.0) | 19.7 (20.0) / 19.7 (20.1) | 139.3 (144.4) / 138.9 (141.0) | 3335 / 3335 | 36.1 / 36.1 | 3/2 / 3/2 |
| Nested / snapshot | yes | 168.6 (182.5) / 167.9 (171.5) | 28.7 (34.3) / 28.8 (29.9) | 19.6 (19.9) / 19.7 (19.9) | 139.0 (153.6) / 139.1 (142.6) | 1973 / 1973 | 35.2 / 35.3 | 3/2 / 3/2 |
| Nested / impact | yes | 201.1 (206.0) / 205.3 (215.7) | 60.8 (63.3) / 66.6 (70.5) | 48.3 (49.3) / 48.2 (49.0) | 139.8 (144.6) / 138.8 (147.3) | 2061 / 2061 | 35.9 / 36.8 | 4/5 / 4/5 |
| Large / audit | yes | 250.9 (257.3) / 251.1 (262.0) | 99.8 (102.7) / 101.0 (104.3) | 82.2 (104.9) / 82.5 (83.9) | 150.6 (154.8) / 150.6 (159.1) | 247384 / 247384 | 44.2 / 43.1 | 104/2 / 104/2 |
| Large / snapshot | yes | 235.7 (244.5) / 237.8 (249.7) | 96.2 (103.9) / 98.4 (102.7) | 83.9 (86.6) / 85.0 (85.8) | 138.4 (141.5) / 139.0 (147.1) | 3626 / 3626 | 42.6 / 42.5 | 104/2 / 104/2 |
| Large / impact | yes | 270.5 (301.4) / 277.6 (283.7) | 129.3 (146.9) / 135.5 (138.1) | 115.2 (117.4) / 111.1 (112.8) | 141.2 (154.5) / 141.5 (145.4) | 91447 / 91447 | 42.8 / 44.7 | 105/5 / 105/5 |

All large and nested semantic signatures matched. The three small-fixture
differences are the expected constant-resolution improvement: the candidate
resolves the literal Array#join name Plugins::Current, adds its graph edge,
removes the unresolved const_get warning, and moves the file from
without-references to dynamic-only. The impact target set is unchanged. No
semantic fields were filtered to make this comparison pass.

The lockfile SHA-256 was
8bfa124e17aac5cc62020cc784722a0291a3d401d15ceb2637d581f5ffed09af. The
reference and candidate lib/ source digests were
cd2ec307bce4678b71f343212c85b6771cff31143e622aea40d2f786cb288791 and
ff292a2682cf759565c10d947d1f1c3e76bd4cbe68372bfee7ed9fa548bd07c9. The full
JSON report stays outside the checkout.

The earlier O4.3 measurements below retain their original values and legacy-harness context.

### O4.3 result and decision

The paired run used alpha.4 source at `05a71d6b08cf7f99c80ec6f215f2b866c7546e54`
and the O4.3 candidate. The large fixture was archived from release-work start
`893bd6ee24a241ea8f2ddb325420822ea158f275`, as described above. It used Ruby
3.4.9, Bundler 4.0.10, and 20 measured samples after two warm-ups. Values below
are alpha.4 / candidate; times are milliseconds, output is median bytes, and
peak RSS is the maximum child high-water mark across the cold and warm samples.

| Fixture | Cold process wall median (p95) | Warm analysis median (p95) | Output bytes | Peak RSS MB | Parses / Git calls |
| --- | ---: | ---: | ---: | ---: | ---: |
| Small | 177.12 (187.00) / 178.78 (209.64) | 24.47 (26.10) / 25.02 (29.87) | 238 / 238 | 36.7 / 36.6 | 13 / 13; 2 / 2 |
| Nested | 175.59 (191.95) / 177.71 (195.32) | 23.64 (24.92) / 27.08 (32.31) | 185 / 185 | 36.7 / 36.6 | 3 / 3; 2 / 2 |
| Large | 245.61 (254.65) / 252.63 (279.39) | 86.36 (101.10) / 86.67 (91.11) | 268 / 268 | 44.7 / 44.6 | 104 / 104; 2 / 2 |

The normalized signatures, findings, warnings, completeness, and output sizes
matched in all three paired audit profiles. Timings do not show a reliable
overall speedup: small, nested, and large medians moved slightly upward, and
p95 varied by fixture.

The table below preserves the historical O4.3 candidate-only values. At that
time, alpha.4 was profiled through a legacy audit-only harness. The current
protocol pairs audit, snapshot and impact; only review and session startup are
candidate-only. Each time is median (p95) in milliseconds; parse and Git counts
are per warm invocation. Fixture sizes are the indexed Ruby file counts from
the audit.

| Fixture (Ruby files) | Operation | Cold analysis | Cold Ruby process wall | Warm analysis | Output bytes | Peak RSS MB | Parses / Git calls |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Small (13) | Snapshot | 28.26 (35.65) | 178.07 (191.06) | 21.16 (22.42) | 2,003 | 37.0 | 13 / 2 |
| Small (13) | Impact | 65.75 (71.03) | 213.51 (224.90) | 49.62 (59.06) | 3,824 | 38.5 | 14 / 5 |
| Small (13) | Review | 195.41 (220.35) | 357.15 (391.50) | 162.85 (192.28) | 2,435 | 41.2 | 14 / 17 |
| Small (13) | Session start | 156.13 (182.52) | 309.85 (345.15) | 133.75 (146.61) | 0 | 40.0 | 0 / 14 |
| Nested (3) | Snapshot | 25.69 (28.35) | 177.65 (189.82) | 20.79 (22.48) | 1,973 | 36.9 | 3 / 2 |
| Nested (3) | Impact | 64.12 (76.81) | 213.95 (232.30) | 49.58 (54.86) | 2,061 | 38.4 | 4 / 5 |
| Nested (3) | Review | 186.89 (195.26) | 338.89 (358.98) | 159.28 (200.35) | 2,435 | 40.6 | 4 / 17 |
| Nested (3) | Session start | 157.88 (171.04) | 312.19 (337.55) | 139.86 (170.83) | 0 | 40.2 | 0 / 14 |
| Large (104) | Snapshot | 91.87 (100.29) | 243.20 (255.20) | 82.65 (86.28) | 3,626 | 45.6 | 104 / 2 |
| Large (104) | Impact | 132.21 (139.05) | 282.60 (302.47) | 114.34 (117.40) | 91,447 | 45.9 | 105 / 5 |
| Large (104) | Review | 287.56 (331.90) | 446.23 (487.62) | 247.77 (270.44) | 2,436 | 48.1 | 105 / 17 |
| Large (104) | Session start | 171.97 (203.48) | 326.86 (378.94) | 149.56 (160.16) | 0 | 40.1 | 0 / 14 |

Review was also measured before and after the O4.3 parse reuse in two independent
runs per version. Values are warm median (p95) milliseconds. The unchanged
signatures confirmed equivalent findings and target sets.

| Fixture | Pre-O4.3 run 1 | Pre-O4.3 run 2 | O4.3 run 1 | O4.3 run 2 | Parse calls |
| --- | ---: | ---: | ---: | ---: | ---: |
| Small | 166.17 (186.43) | 152.50 (159.28) | 162.85 (192.28) | 168.13 (199.85) | 15 → 14 |
| Nested | 163.95 (194.79) | 149.78 (157.63) | 159.28 (200.35) | 161.80 (171.22) | 5 → 4 |
| Large | 247.67 (277.80) | 237.60 (287.71) | 247.77 (270.44) | 250.38 (293.05) | 106 → 105 |

The repeated timing ranges overlap, so the parse reduction does not support a
reliable speedup claim. Current-source files are each parsed once. Since the
measured redundancy was within one command and no cross-command reuse need was
shown, no persistent cache was added.

The paired report was generated on Darwin 27.0.0 arm64 with 8 processors and
lockfile SHA-256
`8bfa124e17aac5cc62020cc784722a0291a3d401d15ceb2637d581f5ffed09af`.
The alpha.4 and candidate `lib/` digests were
`4ef43d2c5cc0f0a22f30a59d4cd25440d4f52d091ae928e7cb5af8c2ae3bdfc8` and
`3427a28d0dc963c5b5426f33fd62c1057e0eae19e8d5db56dd7d2c47896c7656`.
Its JSON stays outside the checkout; regenerate it with the command above and
the pinned source and fixture setup to inspect cold, warm, startup, memory,
output-size, parse, and Git-call measurements.
