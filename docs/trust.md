# Why you can trust this — and how to check

QuotaBar reads the credentials your AI CLIs already store. You should not take
that on faith from a stranger on the internet. Everything below is a claim you
can verify yourself, with the command to verify it.

## What notarization does and does not mean

The download is signed with a Developer ID certificate and notarized by Apple.
That means Apple holds a **verified real-world identity** for the developer and
has malware-scanned the binary. Check it yourself:

```bash
codesign -dv --verbose=4 "/Applications/QuotaBar.app"
spctl -a -vv "/Applications/QuotaBar.app"
```

It does **not** mean Apple audited how the app handles your data. Apple's App
Review does not meaningfully audit that either — so rather than lean on a badge,
here are four claims you can test.

## Claim 1 — it never asks you for a token

There is no field anywhere in the app to paste a secret into. It reads what
Claude Code, Codex, Grok and Gemini have already stored on your Mac. Open the
app and look; that one takes ten seconds.

## Claim 2 — exactly one outbound host

Only Claude has a usage endpoint. Codex, Grok and Gemini figures come from local
files and involve **no network request at all**.

Verify with Little Snitch, LuLu, or the built-in:

```bash
sudo lsof -i -a -c QuotaBar     # sockets held by the app
nettop -p "$(pgrep -x QuotaBar)"  # live connections
```

You should see `api.anthropic.com` and nothing else. If you have automatic
updates enabled you will also see the update host — that request carries no
credentials and no identifiers.

## Claim 3 — the token is never stored, logged, or exported

It is read at the moment of the request and discarded. Nothing writes it
anywhere. The whole of the credential handling is in one file,
`QuotaBar/Providers/ClaudeProvider.swift` — about 175 lines. The part that
matters:

```swift
var request = URLRequest(url: usageURL)
request.setValue("Bearer \(credentials.accessToken)",
                 forHTTPHeaderField: "Authorization")
request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
```

That is the only use of the token in the codebase. Search for yourself:

```bash
git grep -n "accessToken"
```

Two deliberate decisions in the same file:

- **No OAuth refresh.** Anthropic rotates refresh tokens, so spending Claude
  Code's would log you out of your own CLI. An expired token becomes "please log
  in" instead.
- **The Keychain is read through `/usr/bin/security` with a five-second
  deadline**, not `SecItemCopyMatching`. The direct API blocks uninterruptibly on
  the approval dialog macOS raises — measured at ten minutes. A subprocess can be
  killed.

## Claim 4 — diagnostics cannot leak

The support export is built by *inclusion*: only known-safe fields are added, and
tokens, `Authorization` headers, email addresses, home-directory paths and your
usage percentages are stripped. It is pretty-printed so you can read the whole
file before sending it.

The test that enforces this feeds deliberately leaky input and asserts none of it
survives — `QuotaBarTests/Services/DiagnosticsExporterTests.swift`.

## Claim 5 — the tests run in public

Every push runs the full suite on GitHub Actions. A red badge is a real signal,
not decoration.

## Context Ledger

The Context page reads other tools' configuration — `CLAUDE.md`, skills,
agents, plugin manifests, MCP server lists — and never writes any of it.
Watch for yourself: open the Context page, then check nothing changed.

```bash
find ~/.claude ~/.codex ~/.gemini ~/.grok -newermt '-5 minutes' 2>/dev/null
```

Empty output means nothing under those directories was modified.

The transcript scanner ("Detect unused MCP servers" in Settings) is
off by default and, unlike everything else on this page, it opens actual
conversation transcripts — `~/.claude/projects/**/*.jsonl` — rather than
configuration. Verify it stays off until you turn it on:

```bash
# With the setting off, leave the app running for a minute, then check that
# no transcript's access time moved — reading a file updates atime even
# though it never writes anything, so this is the honest signal here.
find ~/.claude/projects -name '*.jsonl' -newerat '-2 minutes' 2>/dev/null
```

Empty output means no transcript was opened. Turn the setting on in
Settings and run the same command again — now the transcripts you have
used recently should appear, because that is what the setting does.

One path is read on every refresh regardless of that setting:
`~/.codex/sessions/**/rollout-*.jsonl`. That is not the transcript scanner —
it is how Codex's own quota numbers have always been read, unrelated to this
feature and predating it. See [privacy.md](privacy.md#context-ledger) for
exactly what is extracted from each path.

### Opening a file, and what "rendered" means

The Context and Instructions pages can open a listed file in whatever
application Launch Services already associates with it — the same
`NSWorkspace.shared.open` call Finder itself uses when you double-click a
file. QuotaBar never changes that association, never writes to the file,
and never opens anything you did not click; see
`QuotaBar/Features/FileOpener.swift`.

`CLAUDE.md`-style files are rendered as Markdown, not shown as raw text,
which makes their links live: clicking an `http` link opens your default
browser, and a relative link resolves to a `file://` URL and goes to
Launch Services the same way the Open button does. A rendered document is
not inert — a link in a file you did not write deserves the same caution
you would give a link anywhere else.

## What the app cannot promise

Honesty about the limits:

- **It is not sandboxed.** It cannot be — reading another app's Keychain item and
  another CLI's logs is impossible under App Sandbox, which is also why it is not
  on the Mac App Store. So the technical enforcement is Apple's identity check
  plus your ability to read the source, not an OS-level cage.
- **Updates are code you have not read.** If that bothers you, turn automatic
  updates off in Settings and build from source.
- **Gemini's numbers are estimates.** Google publishes no quota. Every Gemini
  figure is marked with a `~`, and Gemini is never suggested as the provider to
  switch to.

## Building it yourself

If you would rather not trust any binary:

```bash
git clone https://github.com/bbastia/quotabar.git
cd quotabar/NativeApp
brew install xcodegen
bash scripts/generate_app_icons.sh && xcodegen generate
xcodebuild -project QuotaBar.xcodeproj -scheme QuotaBar -configuration Release build
```

The paid download exists so you do not have to do that, and so the project can
keep being maintained. It is the same code.

## Continuity Mode access check

To verify Continuity stays inert while off:

1. Confirm Continuity Mode is disabled in Settings.
2. Note the access times on a Claude transcript under `~/.claude/projects`.
3. Relaunch QuotaBar and wait for a usage refresh.
4. Confirm those transcript access times did not move because of Continuity.

Codex quota parsing still reads rate-limit records from rollout files regardless
of Continuity, so access-time checks on Codex logs cannot prove the whole file
was ignored — only that Continuity message extraction was not enabled.

## Tracked handoff storage check

A copied handoff is tracked so QuotaBar can notice a pickup and offer a return.
To see exactly what that writes:

```bash
defaults read app.quotabar.QuotaBar continuityRelayReceipts
```

The value is JSON: provider IDs, opaque session fingerprints, a hashed project
fingerprint, timestamps, a branch name, a commit SHA, a changed-file count, a
hashed status digest, and a status. No repository path, prompt, response,
handoff Markdown, file name, or diff content appears — and the copied prompt
carries no tracking identifier of any kind.

Turn Continuity Mode off in Settings and run the command again: it reports that
the key does not exist.

## Activity Breakdown checks

Activity Breakdown claims that classification is local, that only aggregates
are stored, and that nothing about it enters diagnostics. Each of those is a
command you can run against this repository.

**The evidence model carries no text, path, or session identifier.** Read the
whole struct; it has six fields and none of them is a string of yours:

```bash
sed -n '/struct ActivitySegmentEvidence/,/^}/p' \
  NativeApp/QuotaBar/Activity/ActivityAttributionModels.swift
```

**The stored table has aggregate columns only.** Provider, window label, reset
time, interval bounds, category, quota delta, confidence — no seventh column
where a prompt could hide:

```bash
sed -n '/CREATE TABLE IF NOT EXISTS activity_attribution/,/);/p' \
  NativeApp/QuotaBar/Persistence/HistoryStore.swift
```

You can also look at your own database directly:

```bash
sqlite3 ~/Library/Application\ Support/app.quotabar.QuotaBar/history.sqlite3 \
  'SELECT * FROM activity_attribution LIMIT 5;'
```

**Diagnostics has no category, percentage, coverage, or segment field.** The
export is built by inclusion, and these searches come back empty:

```bash
grep -nE 'ActivityCategory|quotaDelta|coverage|segmentCount|breakdowns' \
  NativeApp/QuotaBar/Services/DiagnosticsExporter.swift
```

**The feature adds no network destination.** Nothing under the activity
directory opens a connection of any kind:

```bash
grep -rnE 'URLSession|URLRequest|http|Process\(' NativeApp/QuotaBar/Activity/
```

**Opting out both resets the scanners and clears the store.** Both calls are in
one place, so neither can be quietly dropped:

```bash
grep -n -A6 'func setEnabled' \
  NativeApp/QuotaBar/Activity/ActivityAttributionCoordinator.swift
```

What this cannot prove: the categories themselves are an estimate. QuotaBar
classifies the work you asked for, not the work that happened, and never claims
a category figure is exact or vendor-reported.

## Adaptive Spike Guard checks

Adaptive Spike Guard claims that a spike's aggregate is stored, that the project
names behind it are not, that a notification never carries one, and that nothing
it does touches a running CLI. Each is a command.

**The stored table has no column a project could hide in.** Fifteen aggregate
columns, and not one of them is a string of yours:

```bash
sed -n '/CREATE TABLE IF NOT EXISTS spike_events/,/);/p' \
  NativeApp/QuotaBar/Persistence/HistoryStore.swift
```

Your own database says the same thing:

```bash
sqlite3 ~/Library/Application\ Support/app.quotabar.QuotaBar/history.sqlite3 \
  'PRAGMA table_info(spike_events);'
```

**The notification planner is not given a project to leak.** Read its whole
signature — it takes an assessment, an alert request, and three consent flags:

```bash
sed -n '/static func plan/,/-> NotificationPlanning.Alert?/p' \
  NativeApp/QuotaBar/Services/SpikeGuardNotificationPlanning.swift
```

**Diagnostics exports four health fields and nothing else:**

```bash
sed -n '/struct SpikeGuardDiagnostics/,/^    }/p' \
  NativeApp/QuotaBar/Services/DiagnosticsExporter.swift
grep -nE 'projectName|sessionKey|observedRate|multiplier|eventID' \
  NativeApp/QuotaBar/Services/DiagnosticsExporter.swift
```

The second search comes back empty.

**The transient values are transient.** The only type carrying a project name is
built in memory and handed to the view; these searches find no persistence of it:

```bash
grep -rnE 'projectName|sessionKey|cwd' NativeApp/QuotaBar/Persistence/
grep -n 'struct SpikeContributor' -A 14 \
  NativeApp/QuotaBar/SpikeGuard/SpikeGuardCoordinator.swift
```

**Nothing controls a CLI, and nothing opens a connection.** The feature's whole
directory contains no process launch and no network call:

```bash
grep -rnE 'Process\(|URLSession|URLRequest|kill|terminate' \
  NativeApp/QuotaBar/SpikeGuard/ NativeApp/QuotaBar/Features/SpikeGuard/
```

**The clipboard action cannot be handed a project.** It accepts two providers:

```bash
grep -n -A6 'func copySwitchGuidance' \
  NativeApp/QuotaBar/SpikeGuard/SpikeGuardActionService.swift
```

What this cannot prove: which project actually spent the quota. QuotaBar can see
that a project has live local sessions while a spike is happening — a
correlation, and one it labels `likely` or `possible` rather than dressing up as
a measured share.
