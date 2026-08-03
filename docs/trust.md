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
