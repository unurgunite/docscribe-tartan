# docscribe-tartan

Docscribe collector plugin that verifies Ruby sources through the TARTAN
JSON-RPC daemon over a Unix socket. When the daemon is unavailable it falls
back to the `tartan` CLI and prints one warning. No call goes through a shell.

The plugin replaces Docscribe's fallback (`Object`) types with the types TARTAN
proved for each method and can add a verified note tag to proven methods.

## Requirements

- Ruby >= 2.7
- docscribe >= 1.7.0
- tartan >= 0.1.12 with the `server` command (the v0.1.12 server protocol has
  `verify` returning per-method `types`)

## Installation

Add the gem to your Gemfile:

```ruby
gem 'docscribe-tartan'
```

## Configuration

Docscribe loads `plugins.require` entries as paths relative to the config
directory. Point it at a small wrapper file that requires the gem:

```ruby
# docscribe_plugins.rb
require 'docscribe-tartan'
```

```yaml
# docscribe.yml
plugins:
  require:
    - ./docscribe_plugins

tartan:
  enabled: true
  binary_path: tartan
  auto_start_server: true
  mode: fallback_and_verify
  emit_verified_tag: true
  verified_tag_name: note
  verified_tag_text: "Verified by TARTAN (Lean 4)"
  timeout_ms: 5000
```

The plugin reads the `tartan:` section from the Docscribe config. Missing keys
use the defaults above.

### Modes

| Mode | Types overridden | Verified note | Warnings |
| --- | --- | --- | --- |
| `fallback_and_verify` | proven, conditional | proven | refuted |
| `fallback_only` | proven, conditional | none | none |
| `verify_all` | proven, conditional | proven | refuted, cutoff |
| `strict` | proven, conditional | proven | refuted, cutoff |

### Transport and timeout

The client connects to `TARTAN_SOCKET`, or
`$XDG_CACHE_HOME/tartan/tartan.sock` when the variable is unset. If the socket
is missing and `auto_start_server` is true, the client starts
`tartan server --socket PATH` and stops it when the process exits.

Every request uses `timeout_ms` as its deadline. A timed-out or unreachable
daemon falls back to `tartan ir --format json` and `tartan verify --format
json`, and the plugin reports the fallback once per run.

## Behavior

- Only `proven` and `conditional` methods receive type overrides. `Object` and
  `top` types are skipped so Docscribe's own inference is not replaced by a
  non-answer.
- Return types and parameter types use the TARTAN type encoding and are rendered
  in YARD syntax (`Integer`, `Array<String | Integer>`, `Hash<String, Integer>`,
  `(Integer, String)`).
- The verified tag is added only for `proven` methods when
  `emit_verified_tag` is true and the mode is not `fallback_only`.
- Repeated runs are idempotent: the generated tag is not duplicated.
- Missing Tartan or a transport failure prints one warning and leaves
  Docscribe's inference in place.

## Releasing

Run the **Release** workflow from `master` with the version you want to publish:

1. Merge the release branch into `master` with a merge commit.
2. Run **Release** with the version without the `v` prefix. It refuses a version that differs from
   `lib/docscribe/tartan/version.rb`, a tag that already exists, or a commit that is not on `master`.
3. It runs the CI workflow, builds the gem, pushes it to RubyGems, then creates the `v<version>` tag and the GitHub
   release with the `.gem` attached.

Pushing a `v*.*.*` tag runs the same workflow. Publishing reads the repository secret `RUBYGEMS_API_KEY`.

## Development

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
