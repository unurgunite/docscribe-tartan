## Summary

<!-- One-paragraph explanation of the change. -->

## Changes

<!-- Bullet list of what changed and why. -->

## Verification

- [ ] `bundle exec rspec` passes
- [ ] `bundle exec rubocop` reports no offenses
- [ ] `BUNDLE_GEMFILE=Gemfile_2_7 bundle exec rspec` passes on Ruby 2.7 when the
      change can behave differently there
- [ ] `gem build docscribe-tartan.gemspec` packages no specs, workflows or
      documentation files

## Checklist

- [ ] Branch is based on the release branch (`v*.*.*`), or is `system/*`
      targeting `master`
- [ ] PR title starts with `[<version>] ` for a release branch change
- [ ] Repository text is English and names no external task tracker
