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
  declarations:                    # optional path to a TARTAN declarations document
  method_scope: file               # file (default) or documented
  workspace:                       # optional Lean project root for an auto-started daemon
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

### Method scope

`method_scope: file` (the default) verifies the whole source in one request and
replaces types for every proven method. `method_scope: documented` checks only
the methods that have a YARD tag (such as `@return` or `@param`) in a `#`
comment or a `=begin`/`=end` block directly above the `def` (or its `sig`), one
`verify_method` request per symbol. Untagged methods are left to Docscribe
inference, and a method the daemon does not know about is skipped with one
warning while the rest of the file is still checked.

### Declarations

Without a declarations document the daemon compares a method's inferred type with itself, which is true by
construction and proves nothing about the declared signature. Set `declarations` to a TARTAN declarations document
and the plugin sends each file with a copy pruned to the methods that file defines.

A signature is kept only when the file defines a method with that symbol and the same parameter names. One that
names a method the file lacks, a parameter it does not take, or a type that is not a type expression is dropped. A
file with no matching signature is sent without declarations, exactly as if none were configured. An unreadable or
malformed document warns once per run and is not sent.

### Transport and timeout

The client connects to `TARTAN_SOCKET`, or
`$XDG_CACHE_HOME/tartan/tartan.sock` when the variable is unset. If the socket
is missing and `auto_start_server` is true, the client starts
`tartan server --socket PATH` and stops it when the process exits.

The daemon needs a Lean project, so the client starts it in `workspace` when
that key is set. Point it at the TARTAN checkout (the directory that contains
`lean/`) or at a directory with its own `lakefile`. When `workspace` is empty
and `binary_path` is inside a checkout, the client uses that checkout. Relative
file paths sent to the daemon are expanded against the Ruby process, so a
daemon started elsewhere still checks the file the client means.

Every request uses `timeout_ms` as its deadline. The client sends the same
`timeout_ms` to the daemon, which answers a request that ran past it with
JSON-RPC error `-32000`; the client treats that reply as a timeout. A timed-out
or unreachable daemon falls back to `tartan ir --format json` and `tartan
verify --format json`, and the plugin reports the fallback once per run. When
several methods of the same file fall back, the client reads that file once and
answers every method from the same CLI result.

### Per-method checks

`Client#verify_method` and `Client#infer_method` ask about one symbol instead of
a whole file. They send the same parameters as `verify_file` plus `symbol` in
report spelling (`build`, `Owner#build`, `Owner.build`) to the daemon's
`verify_method` and `infer_method` methods. `verify_method` returns a `Result`
with that method's report and types; `infer_method` returns the declared and
inferred types alone (`MethodTypes`) and starts no Lean run.

A symbol the file does not produce raises `UnknownMethodError` with the
daemon's message, rather than an empty result. The CLI has no single-method
mode, so the fallback reads the whole file's `tartan ir` output and picks the
method whose symbol matches; `verify_method` also runs `tartan verify` and keeps
that method's report.

## Verified RBS

`exe/docscribe-tartan-rbs` turns TARTAN verdicts into RBS files. Docscribe's
`rbs` command has no plugin hook, so the gem ships this separate executable:

```bash
bundle exec docscribe-tartan-rbs --dry-run lib
bundle exec docscribe-tartan-rbs --output sig lib
```

It reads each Ruby file, asks TARTAN about every method (using `declarations`
and the daemon settings from the same `tartan:` section as the plugin), and
writes `sig/<path>.rbs` unless `--dry-run` is given. Existing files are kept
unless `--force` is passed; `--config path/to/docscribe.yml` selects a non-default
configuration. Files with no methods or unparseable source produce no output
and exit non-zero.

Every method stays in the output and carries a comment:

- `# TARTAN verified: proven (Lean 4)` or `# TARTAN verified: conditional (Lean 4)`
  for a verified signature, with RBS types (`Array[String]`, `String | nil`,
  `[Integer, String]`).
- `# TARTAN unverified: <verdict or cutoff reason>` for a cutoff, a refuted
  goal or a missing report. That signature uses `untyped` for its parameters
  and return type, so a cutoff is never presented as a proven type.

```rbs
class Calc
  # TARTAN verified: proven (Lean 4)
  def build: (String name) -> Array[String]
  # TARTAN unverified: cutoff.missing_contract
  def hidden: () -> untyped
end
```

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

Releases are made from a shell, not from CI:

1. Merge the release branch into `master` with a merge commit and check out `master`.
2. Run `bin/release` from the repository root. It refuses a dirty working tree, a branch that is not `master`,
   and a tag that already exists, then builds the gem, tags and pushes `v<version>`, and runs `gem push`.
3. RubyGems asks for a one-time password, because the account has multi-factor authentication enabled.
4. Create the GitHub release from the printed link.

The version comes from `lib/docscribe/tartan/version.rb`, so bump it and write the changelog entry before releasing.

## Development

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
