# Offline CI evidence

`evidence --ci-report` reads a bounded local manifest and its artifact files.
It does not fetch CI data, run project code or trust a status copied into a
file. A report stays separate from local receipts and the trusted host adapter.

```sh
bundle exec activeimpact evidence --impact --base main \
  --ci-report artifacts/activeimpact-ci-report.json --json
```

The output includes `evidence.ci_report` with `reported`, `matched`,
`authenticated`, `complete` and `passed` as separate facts. `matched` means the
declared provenance agrees with this checkout and the supplied checks and test
counts reconcile. It does not authenticate the provider or satisfy verification.
Only a `Verification::TrustedHostAdapter` explicitly supplied through the Ruby
API can satisfy a full-suite requirement. A passing local receipt and a green
untrusted report still leave that requirement open.

## Manifest schema 1

The manifest is JSON with these fields:

```json
{
  "schema_version": 1,
  "provenance": {
    "base": "<40 or 64 lowercase hex characters>",
    "head": "<40 or 64 lowercase hex characters>",
    "tested_commit": "<40 or 64 lowercase hex characters>",
    "run_kind": "head",
    "run_id": "<provider run ID>",
    "attempt": 1,
    "suite": "full",
    "inputs_digest": "<64 lowercase hex characters>",
    "content_digest": "<64 lowercase hex characters>",
    "analyzer_version": "<ActiveImpact version>",
    "repository_digest": "<64 lowercase hex characters>",
    "policy_digest": "<64 lowercase hex characters>",
    "eligible_spec_count": 47
  },
  "provider": {"status": "completed", "conclusion": "success"},
  "expected": {"checks": ["full-rspec"], "shards": ["full"]},
  "checks": [{"id": "full-rspec", "kind": "tests", "conclusion": "success"}],
  "executions": [{
    "check": "full-rspec", "shard": "full", "suite": "full", "attempt": 1,
    "conclusion": "success",
    "counts": {"examples": 47, "failures": 0, "errors": 0,
      "unattributed_errors": 0, "skipped": 0, "retries": 0,
      "retry_failures": 0, "retry_errors": 0},
    "junit": "junit.xml"
  }],
  "coverage": null
}
```

The repository digest is SHA-256 of the lowercase `owner/repository` taken from
the GitHub origin URL. The policy digest is SHA-256 of the JSON encoding of the
current policy's `path`, `source_digest` and effective `limits`. Copy the
`provenance` object from ActiveImpact's `evidence --json` output; the packaged
producer example does this. A different repository, base, head, tested commit,
worktree input, analyzer, policy or eligible-spec count is stale. A `merge` run
is retained as a reported fact but remains incomplete because this local
checkout cannot independently identify the tested merge candidate.

`expected.checks` and `expected.shards` must be declared before artifact results
are inspected. `checks` records each expected check and its kind (`tests`,
`coverage` or `quality`). Each execution must belong to a declared check and
shard, name suite `full`, and use the same attempt as the run. A missing check or
shard, cancellation, zero-example execution or skipped example is incomplete.
An attempt mismatch, duplicate example, duplicate artifact, or green provider
result alongside a failed test or coverage check is conflicting. A fully
reported failed run can be `matched` and `complete` while `passed` remains false.

The supported JUnit subset has a `testsuites` or `testsuite` root, suite
counters, test cases with stable `classname` and `name`, and `failure`, `error`,
`skipped`, `rerunFailure` or `rerunError` children. A `testsuites` root may omit
its name; if present, it must name `full`. DTDs, entity declarations, unknown
elements and inconsistent counters are rejected. Test names and failure text
are never returned. Errors outside an example remain unattributed and cannot
claim a target.

The optional coverage artifact supports the SimpleCov 0.22.0 `.resultset.json`
shape: command name to `coverage` to file path to line-hit array. `nil` means a
non-executable line; a positive integer means a hit; zero means executable but
uncovered. Counts merge by file and line using the maximum hit count. Percentages
are never averaged. The producer replaces source paths with hashes before
writing the local artifact. Coverage remains unattributed, branch coverage is
reported unavailable, and a line percentage is never treated as a gate. A
separately declared `coverage` check reports the provider's actual gate result.
Other SimpleCov producer versions and its public `coverage.json` schema are not
accepted by this version.

## Trusted CI producer example

[`activeimpact-ci-report.yml`](../examples/github-actions/activeimpact-ci-report.yml)
runs the full RSpec suite on the pull request head. It uses RSpec's JSON
formatter, hashes test identifiers, and writes the bounded JUnit subset plus a
manifest. It includes a SimpleCov resultset only when the project bundle loads
SimpleCov 0.22.0. The expected check and shard in this example are the single
full-suite job. A matrix workflow must declare its complete expected job and
shard list from workflow configuration before combining results; do not build
that list from uploaded files.

Download the artifact directory and run the command above from the matching
checkout. Inspect the JSON `evidence.ci_report` result. A `matched` green report
shows the actual example and coverage counts, but its `authenticated` field is
false and the top-level verification result remains open. To make a trusted
decision, pass an independently authenticated `TrustedHostAdapter` to the Ruby
API. Never add a CLI trust flag or load an adapter from report data.

Manifest and artifacts are bounded: 5 MiB per file, 20 MiB in total, 32
artifacts, 20,000 JSON entries, 32 XML nesting levels and 400,000 XML events.
Manifest paths are relative to the manifest directory; absolute paths,
traversal, symlinks, duplicate JSON keys, malformed UTF-8, unknown schema
versions and unsafe XML return a generic invalid-report result. Import does not
make network requests or execute report contents.

The feature adds REXML as a runtime dependency because Bundler otherwise blocks
the standard parser in packaged applications. REXML is loaded only with
`--ci-report`; the importer uses its pull parser and rejects DTDs before parsing.
The locked local matrix was qualified with REXML 3.4.4. If rolling back to
alpha.5, remove `--ci-report`; existing receipt readers and the trusted-host
adapter contract remain unchanged.
