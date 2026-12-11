<!--
Title: type(scope): description. The scope is required: all, gs or dr
(main and pre/beta… are for release PRs only). Put ! after the scope for a
breaking change. For feat, fix, perf, refactor and docs, the title becomes
the changelog line. See docs/contributing/commit-and-pr-titles.md.
Link the issue here, e.g. "Fixes #123".
-->

## Why

<!-- The problem, and which game(s) it affects: GS, DR or both. Real game text helps (anonymize character names). -->

## What

<!-- What changed. Note anything that must ship with or after another PR, e.g. "Ship together with #1234". -->

## Testing

<!-- Specs added or run; in-game testing (which game, which frontend). -->

- [ ] `bundle exec rubocop` and `bundle exec rspec` pass locally
- [ ] New or changed public methods have YARD docs (docs/contributing/yard-style-guide.md)
