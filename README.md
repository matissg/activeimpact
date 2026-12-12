# ActiveImpact

ActiveImpact helps Ruby and Rails developers review a change before a refactor.
It parses source with Prism, maps changed files to RSpec examples and traces
references back to callers. Analysis runs locally without booting the application.
Only `verify` executes project hooks or tests.

## Start here

Use Ruby 3.2 or newer. From a checkout of this gem, run `bundle install` and
`bundle exec activeimpact audit .`. To try the local gem in another project,
add it to that project's Gemfile and run Bundler.

```ruby
group :development, :test do
  gem "activeimpact", path: "../activeimpact", require: false
end
```

Run these commands from the project root, even if it is inside a larger Git repository.

```sh
bundle exec activeimpact scan lib
bundle exec activeimpact audit --output reports/review-1
bundle exec activeimpact plan --base origin/main
bundle exec activeimpact impact --base origin/main --json
bundle exec activeimpact check-size --base origin/main
bundle exec activeimpact verify --base origin/main --impact
```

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

| Command | Result |
| --- | --- |
| `plan` | List changed files, runnable specs and unmapped sources. Add `--json` for per-path mappings. |
| `impact` | Extend the plan with transitive callers and their direct spec matches. Add `--json` for affected paths, reference locations and warnings. |
| `check-size` | Check changed Ruby files under `app/` and `lib/`. New bodies allow 15 lines per method and 150 per class or module. |
| `verify` | Check sizes, run the optional quality hook, prepare system specs if requested, then run one `bundle exec rspec` with the selected paths. Use `--impact` for caller-aware selection. |

`impact` builds one current project index per invocation. It reads previous
versions of changed Ruby files in a single Git batch to find callers of renamed
or deleted constants. It follows current references, so removed call sites and
dynamic dispatch can be missing. Review unmapped files and test other affected
behavior separately.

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
`spec/`. Exact matches take precedence over directory fallbacks. An empty plan
skips RSpec and reports the skip. It does not establish that the change is covered.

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
targets belong to one of `spec/models`, `spec/components` or `spec/interactions`,
it sets `COVERAGE_ONLY` to a recursive absolute glob for the corresponding
`app/` directory. Otherwise it scopes the glob to the entire `app/` directory
if present.

## Inspect a project

`scan [PATH]` lists Ruby files by descending physical line count with declaration
counts, including nested types and singleton methods. It accepts a file or
directory and defaults to the current directory. The Ruby API is
`ActiveImpact.scan(path)`. Invalid input or a parse error prevents partial output.

`audit [ROOT]` prints a short summary, including incomplete files and warning
counts. Add `--verbose` to print every warning and file classification, or
`--json` for the full graph and method metrics. With `--output DIR`, the summary
points to the saved report. The new directory contains `audit.json`, `summary.md`
and four reports for each source group. Interaction domains share the same index.
Use a fresh directory for each run. JSON takes precedence over verbose output.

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

## Development

Run `bundle exec rake` for RSpec and Standard Ruby. Build locally with
`bundle exec rake build`. See [contributing expectations](CODE_OF_CONDUCT.md)
and the [MIT license](LICENSE.txt).

To benchmark local checkouts, run
`bundle exec ruby -Ilib benchmark/audit.rb /path/to/app /path/to/another`.
Each JSON line records elapsed analysis time, discovery counts and distinct
routed controllers. Compare repeated runs on the same working trees. Times
exclude startup and report writing. Counts alone cannot measure accuracy.
