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
miss in a high-risk case.

The hidden dynamic fixture deliberately builds a constant name at runtime.
ActiveImpact cannot connect that call statically, so the case must recommend
manual review and the full suite exposes its failure. The nested constant and
deleted-class cases exercise reverse dependency selection. These measurements
describe only this small public corpus; they do not establish general recall or
authorize automatic enforcement by themselves.

See [the paired workflow evaluation protocol](evaluation/README.md) for the
opt-in, offline O4.2 summarizer and synthetic-only study fixture.
