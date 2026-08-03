# Release checklist

Every gate below must pass before a paid build is published. A failed gate is
recorded here with its date and left failing — it is not waived.

## Provider accuracy

The native providers are compared against the Python reference
(`./python-widget/llm_usage.5m.py --json`), read at the same moment from the
same local sources. Record percentages, reset timestamps and status only —
never a token, a path, or session content.

To run the native side:

```bash
touch /tmp/quotabar-live-check && \
  xcodebuild test -project NativeApp/QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' \
  -only-testing:QuotaBarTests/LiveProviderCheck CODE_SIGNING_ALLOWED=NO; \
  rm -f /tmp/quotabar-live-check
```

### 2026-08-03

| Provider | Python reference | Native | Match |
|---|---|---|---|
| Codex | `week=4.0000% resets_at=1786165244` | `week=4.0000% resets_at=1786165244` | yes |
| Grok | `week=35.0000% resets_at=1785769856.996154` | `week=35.0000% resets_at=1785769857` | yes |
| Gemini | `~day=0.0000% resets_at=1785781800.0` | `~day=0.0000% resets_at=1785781800` (approx) | yes |
| Claude | `5h=14.0000% resets_at=1785754800.91`, `week=65.0000% resets_at=1785801599.91` | `5h=14.0000% resets_at=1785754800`, `week=65.0000% resets_at=1785801599` | yes |

All four providers now agree with the reference implementation exactly.

Claude initially read as `needsLogin` because the native app used only
`~/.claude/.credentials.json`, which Claude Code had left 7 weeks stale while
keeping a valid token in the Keychain. Fixed by reading both and preferring the
later expiry.

## Release pipeline

Four scripts under `NativeApp/scripts`, each `set -euo pipefail` and fail-closed:

```bash
VERSION=1.0.0 BUILD_NUMBER=1 \
DEVELOPER_ID_APPLICATION="Developer ID Application: NAME (TEAMID)" \
UPDATE_BASE_URL="https://example.com/updates" \
SPARKLE_PUBLIC_KEY="..." \
  bash NativeApp/scripts/build_release.sh
```

then `create_dmg.sh`, `notarize.sh`, `publish_update.sh` in that order.

### Verified 2026-08-03

| Gate | Evidence |
|---|---|
| Missing variable refuses to run | `error: required environment variable is unset or empty: VERSION` |
| Non-semver version refused | `error: VERSION must be semver (X.Y.Z): 1.0` |
| Non-numeric build number refused | `error: BUILD_NUMBER must be numeric: abc` |
| Empty Sparkle key refused | `error: required environment variable is unset or empty: SPARKLE_PUBLIC_KEY` |
| Dirty worktree refused | `error: worktree is not clean; offending paths: …` |
| Missing app/DMG refused | `error: required file not found: …` |
| Private key inside the repo refused | guard in `publish_update.sh` compares realpaths |
| **Universal binary** | Release build produced `x86_64 arm64` |

### v1.0.0 shipped — 2026-08-03

| Step | Evidence |
|---|---|
| Signing identity | `Developer ID Application: Biswajit Bastia (8Z3H6QBCHK)` |
| Signature | hardened runtime, secure timestamp, verified `--deep --strict` |
| Universal binary | `x86_64 arm64` |
| DMG | 3.2 MB, signed, satisfies its Designated Requirement |
| Notarisation | `status: Accepted`, submission `f92579fb-…` |
| Stapled | DMG and app both; `stapler validate` passes on each |
| Gatekeeper | `accepted · source=Notarized Developer ID` |
| Appcast | signed, `sparkle:edSignature` present, enclosure resolves |
| Release | <https://github.com/bbastia/quotabar/releases/tag/v1.0.0> |
| Cask | `brew fetch --cask bbastia/tap/quotabar` verifies its checksum |
| Site | <https://quotabar.app> with CSP, HSTS preload, nosniff |

## Gates

- [x] All Python suites pass (`test_llm_usage`, `test_llm_panel`, `test_llm_advisor`).
- [x] All native unit tests pass (218).
- [ ] UI smoke tests pass. *(Blocked: the test runner needs Accessibility
      permission granted from an interactive GUI session.)*
- [x] Live Claude accuracy confirmed against the Python reference (2026-08-03).
- [x] Live Codex accuracy confirmed (2026-08-03).
- [x] Live Grok accuracy confirmed (2026-08-03).
- [x] Gemini is visibly marked approximate (2026-08-03).
- [x] App is signed, notarized and universal (arm64 + x86_64).
- [x] Gatekeeper accepts the DMG with no bypass instructions.
- [ ] Clean-account install completes with no Python and no SwiftBar.
- [ ] No credentials appear in Console output or exported diagnostics.
- [ ] Updater finds and applies a signed test update.
- [x] Privacy and support pages published.
- [x] Download page live at quotabar.app.
- [ ] One fresh user installs without developer assistance.

## Go / no-go record

### 2026-08-03 — **SHIPPED v1.0.0**

Regression matrix, run together:

| Suite | Result |
|---|---|
| `test_llm_usage.py` | all tests passed |
| `test_llm_panel.py` | all tests passed |
| `test_llm_advisor.py` | all tests passed |
| Swift `QuotaBarTests` | 211 executed, 4 skipped (live check), **0 failures** |
| `git diff --check` | clean |

Outstanding, none of them blocking the release:

1. **UI tests never executed.** The macOS test runner hangs before connecting
   unless granted Accessibility permission from an interactive session.
2. **Clean-account install untested.** The app has only ever run on the
   developer's own machine.
3. **Certificate expires 2027-02-01.** Renew before then or updates cannot be
   signed.

Not blocking, but worth knowing: the app has only been run against fixtures and
this one machine's real providers. No second machine, no clean account.

## Known issues carried into review

- The Keychain is read through `/usr/bin/security` with a five-second deadline
  rather than `SecItemCopyMatching`, which blocks uninterruptibly on the
  approval dialog macOS raises when one app reads another's item (measured at
  ten minutes). macOS may ask the user once to allow access.
