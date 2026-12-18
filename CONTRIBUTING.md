# Contributing

Thanks for looking at docscribe-tartan. Bug reports and pull requests are both
welcome.

## Reporting bugs

Open an issue with a minimal reproduction. Include:

- Ruby version, docscribe version and docscribe-tartan version
- The `tartan` section of your docscribe configuration, especially `mode`,
  `binary_path` and `timeout_ms`
- The code under check, the command you ran, and the expected and actual output
- Whether the result came from the daemon or from the CLI fallback, and the
  warning the plugin printed, if any

## Pull requests

There are two ways in, depending on whether you have write access to this
repository.

### From a fork (no write access)

1. Fork, then create a branch from the current release branch (`v*.*.*`, not
   `master`).
2. Make your change.
3. Title the PR with the version prefix of that branch:
   `[0.2.1] Report the transport in the result`.
   The title matters: the branch is squash-merged with it, so it becomes the
   commit that lands.
4. Target the release branch, not `master`.
5. Check the boxes in the PR template.

CI checks the PR title instead of the commit subject for pull requests, so your
local commit message can be anything.

### From a branch in this repository (maintainers)

1. Branch from the release branch as `feature/<name>`.
2. Prefix commit subjects with the version: `[0.2.1] Report the transport in the
   result`.
3. Target the release branch.

Branches named `system/*` go straight to `master` instead and take a merge
commit. Use them for repository-wide changes such as CI, documentation and
agent configuration, and for a fix that missed the release branch.

## Before opening the PR

```bash
bundle install
bundle exec rspec
bundle exec rubocop
```

The gem supports Ruby 2.7, so also check the oldest supported interpreter when
your change touches code that a version could read differently:

```bash
BUNDLE_GEMFILE=Gemfile_2_7 bundle exec rspec
BUNDLE_GEMFILE=Gemfile_2_7 bundle exec rubocop
```

The specs use a temporary UNIX socket and a fake `tartan` shell script, so they
do not need a real tartan binary or a Lean toolchain. For a manual check, install
tartan and run docscribe with the plugin enabled.

## Code conventions

- Target Ruby 2.7+: no Ruby-3-only syntax, and no keyword-argument shorthand
  that only newer Rubies accept.
- RuboCop enforces the style; a change is expected to leave zero offenses.
- Keep the public surface small: the plugin talks to tartan over its documented
  JSON-RPC protocol and through the CLI, and does not reach into docscribe
  internals.
- Every behaviour that a user can observe needs a spec, including the paths that
  warn and fall back.
- Repository text is English: code, comments, commit messages and documentation.
