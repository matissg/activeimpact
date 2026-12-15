# ActiveImpact

> **Which specs could break when you change this Ruby file?**
>
> Trace callers, see why each RSpec file was selected, and give your coding agent a test plan it can explain. Analysis runs locally without booting Rails.

[Quick start](#quick-start) · [See the failure](#the-price-spec-passed-the-cart-broke) · [Guides](#guides) · [Codex](#codex-for-agents)

Ruby 3.2+ · `0.1.0.alpha.5` · local static analysis for Ruby and Rails

## Quick start

ActiveImpact needs a Git project and a change to compare. It reads Ruby source and repository metadata; it does not boot your app. `plan` and `impact` are advice only. `verify` runs the selected RSpec files and any hooks you configure, so use it only in a project you trust.

Alpha.5 is not published to RubyGems yet. The pin below is for use after publication. For local candidate testing, see the [contributing guide](docs/contributing.md).

```ruby
source "https://rubygems.org"

group :development, :test do
  gem "activeimpact", "= 0.1.0.alpha.5", require: false
end
```

```sh
bundle install
bundle exec activeimpact version
bundle exec activeimpact plan --base HEAD
```

`--base HEAD` checks local staged, unstaged, and untracked changes. For a branch review, fetch the target branch and use `--base origin/main`; ActiveImpact compares against its merge base. An empty plan means no eligible change was found for that base. It does not mean tests passed or that the change has no impact. See [base selection and setup](docs/getting-started.md).

## The price spec passed. The cart broke.

The installed alpha.5 gem was run in a disposable Ruby project. `Price.v` starts at `1`; its spec checks that the price is positive. `Cart.total` multiplies the price by two, and its spec expects `2`. Changing only `lib/price.rb` to return `2` leaves the price spec green and makes the cart total `4`.

```mermaid
flowchart LR
  cart["Caller<br/>lib/cart.rb"] -->|requires| price["Changed file<br/>lib/price.rb"]
  price -. "plan selects" .-> price_spec["Direct spec<br/>spec/price_spec.rb"]
  cart -. "impact adds" .-> cart_spec["Caller spec<br/>spec/cart_spec.rb"]
```

Solid arrows show a Ruby `require`; dotted arrows show test selection. The diagram describes static file references, not proof of runtime coverage.

Commands use the same changed file and `--base HEAD`:

| Command | What it selects or runs |
| --- | --- |
| `bundle exec activeimpact plan --base HEAD` | Selects `spec/price_spec.rb`. Runs no tests. |
| `bundle exec activeimpact impact --base HEAD --explain` | Adds `spec/cart_spec.rb` through `lib/cart.rb` requiring `lib/price.rb`. Runs no tests. |
| `bundle exec activeimpact verify --base HEAD` | Runs the direct price example; it passes. |
| `bundle exec activeimpact verify --base HEAD --impact` | Runs both examples; the cart example fails because it gets `4` instead of `2`. |

Actual installed-gem output excerpt:

```text
$ bundle exec activeimpact plan --base HEAD
RSpec plan · changed files only · no tests run
1 of 2 specs selected (50.0%)
0 changed specs · 1 further exact match · 0 fallback-only specs
Selected specs:
  spec/price_spec.rb

$ bundle exec activeimpact impact --base HEAD --explain
Change impact · static caller analysis · no tests run
1 changed path + 3 additional paths = 4 affected paths
1 direct spec + 1 additional spec = 2 of 2 specs (100.0%)
Caller analysis added 1 additional spec from 3 additional paths; 1 caller-linked spec was already selected.
spec/cart_spec.rb: additional target via lib/cart.rb (exact spec convention).
  lib/cart.rb:1 --require_relative / price→ lib/price.rb

$ bundle exec activeimpact verify --base HEAD
1 example, 0 failures

$ bundle exec activeimpact verify --base HEAD --impact
       expected: 2
            got: 4
2 examples, 1 failure
```

This excerpt comes from the installed candidate; the generated fixture's base hash and unchanged diagnostics are omitted. After correcting the value, both examples passed in a direct RSpec run. A broad fallback may select extra specs when static evidence cannot safely narrow the set. Review the reasons and follow a full-suite recommendation when shown. Caller discovery is a useful map, not a guarantee that every affected behavior is covered.

## Choose a command

| Need | Command |
| --- | --- |
| See specs matched directly to changed files | `bundle exec activeimpact plan --base origin/main` |
| Add specs for static callers | `bundle exec activeimpact impact --base origin/main --explain` |
| Check policy findings without running tests | `bundle exec activeimpact review --base origin/main --json --summary` |
| Execute the selected specs | `bundle exec activeimpact verify --base origin/main --impact` |
| Inspect structure and dependencies | `bundle exec activeimpact audit` or `bundle exec activeimpact snapshot` |

For an agent, keep the evidence bounded and explicit:

```sh
bundle exec activeimpact impact --base origin/main --explain --json --summary
```

Review warnings, unsupported and unmapped paths, and the recommendation before choosing checks. Static analysis ends at selection and explanation. `verify` begins execution; it checks sizes, runs configured hooks, then makes one RSpec invocation. Run the full suite when the recommendation or your knowledge of the project calls for it.

## Guides

These alpha.5 guides are included in the gem:

[Browse the guide index](docs/README.md).

- [Getting started and upgrading](docs/getting-started.md)
- [Reviewing and testing changes](docs/reviewing-testing.md)
- [Agents and CI](docs/agents-ci.md)
- [Architecture and reference](docs/architecture-reference.md)
- [Contributing](docs/contributing.md)

## Codex for agents

Codex hooks are optional and project-local. The packaged [Codex setup guide](examples/codex/README.md) explains installation, verification, recovery, and uninstall. Hooks do not edit global settings. A separate [GitHub Actions example](examples/github-actions/activeimpact-trusted-review.yml) describes a read-only trusted reviewer; the active workflow remains on its full Ruby matrix.

## Support and license

Report issues in the [GitHub repository](https://github.com/matissg/activeimpact). Contributions follow the [Code of Conduct](CODE_OF_CONDUCT.md). ActiveImpact is released under the [MIT license](LICENSE.txt).
