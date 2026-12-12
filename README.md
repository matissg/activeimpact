# ActiveImpact

Find large Ruby files before planning a refactor. ActiveImpact uses Prism to count
class, module and method definitions without loading the application. This early
preview inventories source files. It makes no claims about runtime use or safe removal.

## Try it locally

With Ruby 3.2 or newer, run these commands from the project directory.

```sh
bundle install
bundle exec activeimpact version
bundle exec activeimpact scan lib
bundle exec activeimpact scan lib/activeimpact.rb
```

Pass a Ruby file or a directory. With no path, the scan starts in the current
directory. Directory scans include matching `.rb` files recursively and skip
hidden directories. Point it at `app` or `lib` to avoid scanning vendored gems.

The command prints tab-separated rows, largest file first. Lines include comments
and blanks. Counts include nested declarations and singleton methods defined with
`def`. A parse error or invalid input causes a nonzero exit.

## Development

Run `bundle exec rake` for RSpec and Standard Ruby.
See [contributing expectations](CODE_OF_CONDUCT.md) and the [MIT license](LICENSE.txt).
