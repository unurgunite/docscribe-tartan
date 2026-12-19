## [0.3.3] - 2026-12-19

- Added socket-first TARTAN verification client with CLI fallback and timeout handling.
- Added collector plugin that replaces fallback types, adds a verified note tag, and warns on refutations and cutoffs according to the configured mode.
- Added the GitHub Actions CI workflow, which checks Ruby 2.7 and every Ruby 3 minor up to 4.0, and the `bin/release` script.
- Added `tartan.declarations`: a declarations document is pruned to the methods the source file defines before it is sent, and a document that describes nothing in the file is not sent at all.
- The client sends `timeout_ms` to the daemon and treats its `-32000` timeout reply as a timeout, falling back to the CLI with the same warning as an unreachable daemon.
- Added `Client#verify_method` and `Client#infer_method`, which ask the daemon about one symbol over `verify_method`/`infer_method`. An unknown symbol raises `UnknownMethodError` instead of returning an empty result, and the CLI fallback filters `tartan ir` by symbol.
- The CLI fallback reads each file once even when documented mode asks about several of its methods.
- `workspace` starts an auto-started daemon in the Lean project instead of the Ruby project, and file paths are sent absolute so the daemon checks the file the client names.
- Added `docscribe-tartan-rbs`, a standalone RBS generator backed by TARTAN verdicts: proven and conditional methods get RBS signatures, while cutoff, refuted and missing methods stay `untyped` with an explicit unverified comment.
- `TARTAN_TIMEOUT_MS` overrides `timeout_ms`, and the client rejects a TARTAN older than 0.1.16 after checking the daemon `ping` response or `tartan --version`.
- The README shows the project logo, minimum Docscribe and TARTAN versions, and the logo attribution.


## [0.1.0] - 2026-12-17

- Initial release
