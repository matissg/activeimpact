# ActiveImpact

**The price spec passed. The cart broke.** Change `Price.v` from `1` to `2` and direct verification still passes. Add `--impact` and ActiveImpact follows the caller to the cart spec. It expected `2` and got `4`.

ActiveImpact traces Ruby and Rails callers and explains which RSpec files to run. Analysis stays local and works without booting Rails.

[Quick start](#quick-start) · [Price and Cart](#price-and-cart) · [Guides](#guides) · [Codex](#codex-for-agents)

## Quick start

Use Ruby 3.2+ and a Git project. Check [RubyGems versions](https://rubygems.org/gems/activeimpact/versions) for `0.1.0.alpha.7` before pinning it. If the registry does not list it yet, [install the local candidate](docs/contributing.md#install-a-local-candidate). Once listed, add the pin to your Gemfile.

```ruby
source "https://rubygems.org"

group :development, :test do
  gem "activeimpact", "= 0.1.0.alpha.7", require: false
end
```

```sh
bundle install
bundle exec activeimpact version
bundle exec activeimpact plan --base HEAD
```

`--base HEAD` compares staged, unstaged and untracked changes. For a branch review, fetch the target branch and use `--base origin/main` to compare from the merge base. See [base selection and setup](docs/getting-started.md).

**An empty plan means no specs were selected.** Changed sources can remain unmapped. Review those paths and choose the checks they need. Neither `plan` nor `impact` runs tests. Use `verify` only in a trusted project because it runs RSpec and any configured hooks.

## Price and Cart

In this two-spec project, `Price.v` starts at `1`. Its spec checks that the price is positive. `Cart.total` returns `Price.v * 2` and its spec expects `2`. Change only `lib/price.rb` to return `2`.

```mermaid
flowchart TB
  cart["lib/cart.rb"] -->|requires| price["lib/price.rb"]
  cart -. "impact adds" .-> cart_spec["spec/cart_spec.rb"]
  price -. "plan selects" .-> price_spec["spec/price_spec.rb"]
```

The solid arrow shows the caller's dependency. Dotted arrows show static test selection. Below are excerpts from the installed gem. Each command uses the same change.

```text
$ bundle exec activeimpact plan --base HEAD
1 of 2 specs selected (50.0%)
Selected specs:
  spec/price_spec.rb

$ bundle exec activeimpact impact --base HEAD --explain
1 direct spec + 1 additional spec = 2 of 2 specs (100.0%)
  lib/cart.rb:1 --require_relative / price→ lib/price.rb
```

`impact` adds `spec/cart_spec.rb` through `lib/cart.rb`. Run the two selections to see the difference.

```text
$ bundle exec activeimpact verify --base HEAD
1 example, 0 failures

$ bundle exec activeimpact verify --base HEAD --impact
       expected: 2
            got: 4
2 examples, 1 failure
```

After restoring the price to `1`, both examples pass with `bundle exec rspec`. If automation needs proof that the selected examples ran, [write a receipt and check `evidence`](docs/reviewing-testing.md#verification-receipts). An RSpec filter can skip the cart example and still return success. For offline, untrusted CI artifacts, see the [CI evidence guide](docs/ci-evidence.md).

## Choose a command

| Need | Command |
| --- | --- |
| See specs matched directly to changed files | `bundle exec activeimpact plan --base origin/main` |
| Add specs for static callers | `bundle exec activeimpact impact --base origin/main --explain` |
| Check policy findings without running tests | `bundle exec activeimpact review --base origin/main --json --summary` |
| Execute the selected specs | `bundle exec activeimpact verify --base origin/main --impact` |
| Inspect structure and dependencies | `bundle exec activeimpact audit` or `bundle exec activeimpact snapshot` |

For a compact report that an agent can use, request a JSON summary.

```sh
bundle exec activeimpact impact --base origin/main \
  --explain --json --summary
```

Review warnings, unsupported and unmapped paths, and the recommendation before choosing checks. `verify` checks sizes, runs configured hooks and executes the selected specs in one RSpec process. Run the full suite when the recommendation or your knowledge of the project calls for it.

## Guides

The gem includes the [guide index](docs/README.md) and these alpha.7 candidate guides.

- [Getting started and upgrading](docs/getting-started.md)
- [Reviewing and testing changes](docs/reviewing-testing.md)
- [Offline CI evidence](docs/ci-evidence.md)
- [Agents and CI](docs/agents-ci.md)
- [Architecture and reference](docs/architecture-reference.md)
- [Contributing](docs/contributing.md)

## Codex for agents

Codex hooks are optional and project-local. The packaged [Codex setup guide](examples/codex/README.md) explains installation, verification, recovery, and uninstall. Hooks do not edit global settings. A separate [GitHub Actions example](examples/github-actions/activeimpact-trusted-review.yml) describes a read-only trusted reviewer; the active workflow remains on its full Ruby matrix.

## Support and license

Report issues in the [GitHub repository](https://github.com/matissg/activeimpact). Contributions follow the [Code of Conduct](CODE_OF_CONDUCT.md). ActiveImpact is released under the [MIT license](LICENSE.txt).
