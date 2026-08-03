# Release checklist

Every gate below must pass before a paid build is published. A failed gate is
recorded here with its date and left failing — it is not waived.

## Provider accuracy

The native providers are compared against the Python reference
(`./llm_usage.5m.py --json`), read at the same moment from the same local
sources. Record percentages, reset timestamps and status only — never a token,
a path, or session content.

To run the native side:

```bash
touch /tmp/llmusage-live-check && \
  xcodebuild test -project NativeApp/LLMUsage.xcodeproj -scheme LLMUsage \
  -destination 'platform=macOS' \
  -only-testing:LLMUsageTests/LiveProviderCheck CODE_SIGNING_ALLOWED=NO; \
  rm -f /tmp/llmusage-live-check
```

### 2026-08-03

| Provider | Python reference | Native | Match |
|---|---|---|---|
| Codex | `week=4.0000% resets_at=1786165244` | `week=4.0000% resets_at=1786165244` | yes |
| Grok | `week=35.0000% resets_at=1785769856.996154` | `week=35.0000% resets_at=1785769857` | yes |
| Gemini | `~day=0.0000% resets_at=1785781800.0` | `~day=0.0000% resets_at=1785781800` (approx) | yes |
| Claude | `status=stale` (live fetch failed, cache shown) | `needsLogin` | consistent |

Claude's stored token expired on 2026-06-16, so neither implementation can
reach the usage endpoint. **Claude live accuracy is therefore unverified** and
must be re-checked after logging in to Claude Code — it is a release gate.

## Gates

- [ ] All Python suites pass (`test_llm_usage`, `test_llm_panel`, `test_llm_advisor`).
- [ ] All native unit tests pass.
- [ ] UI smoke tests pass. *(Blocked: the test runner needs Accessibility
      permission granted from an interactive GUI session.)*
- [ ] Live Claude accuracy confirmed against the Python reference.
- [x] Live Codex accuracy confirmed (2026-08-03).
- [x] Live Grok accuracy confirmed (2026-08-03).
- [x] Gemini is visibly marked approximate (2026-08-03).
- [ ] App is signed, notarized and universal (arm64 + x86_64).
- [ ] Gatekeeper accepts the DMG with no bypass instructions.
- [ ] Clean-account install completes with no Python and no SwiftBar.
- [ ] No credentials appear in Console output or exported diagnostics.
- [ ] Updater finds and applies a signed test update.
- [ ] Privacy and support pages published.
- [ ] Purchase delivery and refund email tested end to end.
- [ ] One fresh user installs without developer assistance.

## Known issues carried into review

- Background refresh never reads the Keychain. Reading Claude Code's item from
  another binary makes `SecItemCopyMatching` block on an approval dialog — a
  measured ten-minute hang — so credentials come from
  `~/.claude/.credentials.json`, and the Keychain is consulted only from an
  explicit user action.
