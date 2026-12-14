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
dynamic dispatch, unrelated files, and clean runs. The Rails-shaped fixture uses
ERB and Rails directory conventions with RSpec only, so it remains offline.
The behavior-preserving source edit is labeled clean so its selected tests count
as unnecessary selections.

The JSON report lists the full-suite failure identities beside selected-run
failures and separates each known failure as `caught`, `escalated`, or `missed`.
Clean cases with no selected run count as `skipped`; clean cases with selected
specs count as `clean` and expose unnecessary selection. A false positive is a
selected spec absent from that case's independent `relevant_specs` labels. The
report includes selected spec share, full-suite escalations, false positives,
unmapped or unsupported paths, and explicit numerators and denominators. Ratios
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

Run the public audit benchmark and profile snapshot, impact, review and Codex
session startup on fixed Git fixtures:

```sh
bundle exec ruby benchmark/performance.rb \
  --reference /path/to/alpha4-source \
  --candidate /path/to/candidate-source \
  --fixture small=/path/to/small \
  --fixture large=/path/to/large \
  --fixture nested=/path/to/nested/apps/admin \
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

The reference source runs only the legacy `benchmark/audit.rb` operation.
Snapshot, impact, review and session startup have no alpha.4 equivalent, so
their report rows are candidate-only baselines. Exact audit report signatures
must match before those timings are treated as comparable. Every operation must
return a complete result, and all samples must have the same normalized result
signature.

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

The O4.3 candidate-only profiles cover operations without an alpha.4 counterpart.
Each time is median (p95) in milliseconds; parse and Git counts are per warm
invocation. Fixture sizes are the indexed Ruby file counts from the audit.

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
