# Contributing to QuotaBar

QuotaBar is a macOS 13+ menu-bar app (Swift 6 + SwiftUI) that shows how much
quota is left across the Claude Code, Codex, Grok and Gemini CLIs, forecasts
when each will run out, and reports whether each subscription is worth its
price. Source lives in `NativeApp/QuotaBar/`; tests live in
`NativeApp/QuotaBarTests/`.

Small, focused pull requests are much easier to accept than large ones. Prefer
one logical change per PR.

## Getting set up

**Prerequisites**

- macOS 13 or later
- Xcode 26+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

**Build**

```bash
cd NativeApp && bash scripts/generate_app_icons.sh && xcodegen generate
```

Open the generated `QuotaBar.xcodeproj` in Xcode, or continue with the test
command below.

## Running the tests

All 219 tests must pass before a PR is merged:

```bash
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests \
  CODE_SIGNING_ALLOWED=NO
```

Run this from the `NativeApp/` directory after generating the project.

`LiveProviderCheck` is skipped by default. It only runs when
`/tmp/quotabar-live-check` exists, because it touches your own credentials and
network. Do not enable it unless you intend to.

`ReadmeSnapshotTests` is also skipped unless you are regenerating the README
image. It renders the real menu bar view from fixture data, so the picture in
the README is never anyone's actual usage and cannot drift from the UI:

```bash
TEST_RUNNER_QUOTABAR_SNAPSHOT_DIR="$PWD/../docs/images" \
  xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests/ReadmeSnapshotTests
```

## How this project is tested

There are two layers:

1. **Unit tests for everything.** Tests are written before the implementation.
   Every bug fix should start with a regression test that fails without the fix.
2. **Golden-parity fixtures** generated from the Python reference
   implementation in `python-widget/`, so the Swift forecasting and advisor
   maths cannot silently drift. Fixtures are produced with:

   ```bash
   python3 NativeApp/QuotaBarTests/Fixtures/generate_fixtures.py
   ```

Changing a number in a fixture by hand is almost always the wrong fix. If a
parity test fails, either the Swift code drifted from the reference behaviour
or the fixtures need regenerating after a deliberate change to the shared
maths. Investigate which, rather than editing the JSON to silence the test.

`python-widget/` holds the superseded SwiftBar/Python implementation. It is
kept only because the Swift tests compare against golden fixtures generated
from it. Do not add features there.

## Code style

- 4-space indent
- Lines under 92 characters
- Doc comments only where the reason is not obvious from the code
- No force-unwraps
- Tests are written before the implementation
- Every bug fix gets a regression test first

## Commit messages

- Imperative mood ("add forecast for Gemini", not "added" or "adds")
- Lower-case type prefix: `feat:`, `fix:`, `docs:`, `refactor:`, `build:`
- One logical change per commit
- No AI or assistant attribution trailers

## Opening a pull request

- Describe what changed and why.
- Include test evidence (the actual command and a summary of the result).
- A bug fix must come with a test that fails before the fix.
- CI must be green before merge.

## What is likely to be rejected

- Adding telemetry or analytics of any kind
- Anything that sends a credential anywhere other than the provider that
  issued it
- Anything that writes to, moves or deletes another CLI's files
- New third-party dependencies without a strong reason
- New features in `python-widget/`

## Reporting security problems

Do not open a public issue. See [SECURITY.md](SECURITY.md).
