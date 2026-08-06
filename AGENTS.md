# QuotaBar — instructions for coding agents

A macOS menu-bar app (Swift 6, SwiftUI, XcodeGen) that tracks AI CLI quotas.
Shipped as a signed, notarised, Sparkle-updating direct download plus a
Homebrew cask.

This file is loaded into your context on every request. Keep it short.
`CLAUDE.md` is a symlink to this file — edit this one.

## Releasing — read this before running any release command

**The signing and notarisation credentials already exist. Do not create new
ones.**

- The notarytool credential is stored in the login keychain under the profile
  name **`QuotaBar`** — capital Q, capital B. Scripts read it via
  `--keychain-profile "$NOTARY_PROFILE"`.
- Every release variable lives in **`~/.config/quotabar/release.env`** (mode
  600, deliberately outside the repo). Source it before running any script:

  ```bash
  set -a && source ~/.config/quotabar/release.env && set +a
  ```

- Verify the credential works without touching any secret:

  ```bash
  xcrun notarytool history --keychain-profile QuotaBar
  ```

**Never ask the user for their Apple ID or app-specific password, and never run
`notarytool store-credentials`.** Apple displays an app-specific password exactly
once, at creation, and never again — so a user cannot retype the existing one.
Generating a replacement revokes the working credential and breaks notarisation
until it is re-stored. A session has already made this mistake by inventing a
lowercase profile name `quotabar`, finding nothing, and asking the user to
create a new password. If a profile appears to be missing, run
`NativeApp/scripts/preflight.sh` first — it reports what actually exists.

### Release order

Run `bash NativeApp/scripts/preflight.sh` first; it fails loudly if anything is
missing. Then, from the repo root with `release.env` sourced:

1. `VERSION=X.Y.Z BUILD_NUMBER=N bash NativeApp/scripts/build_release.sh`
2. `VERSION=X.Y.Z bash NativeApp/scripts/create_dmg.sh`
3. `VERSION=X.Y.Z bash NativeApp/scripts/notarize.sh` — staples **both** the DMG
   and the app bundle
4. `VERSION=X.Y.Z bash NativeApp/scripts/publish_update.sh` — Sparkle zip and
   signed appcast
5. `gh release create vX.Y.Z --notes-file <notes> build/QuotaBar-X.Y.Z.dmg build/publish/QuotaBar-X.Y.Z.zip build/publish/appcast.xml`
6. `VERSION=X.Y.Z bash NativeApp/scripts/publish_cask.sh` — must run **after**
   the GitHub release exists; it hashes the published DMG, not the local one

### Two traps that have already cost a release each

- **The app bundle needs its own staple, not just the DMG's.** Sparkle ships a
  zip of the bundle, so an in-app update carries whatever is stapled to the app.
  `spctl` will not catch this — it accepts an unstapled app by asking Apple over
  the network, so the build machine sees success while an offline user's update
  fails. Only `xcrun stapler validate` reads the ticket from the bundle.
  `publish_update.sh` now refuses to build the zip without it.
- **`publish_cask.sh` downloads the published DMG on purpose.** Do not "fix" it
  to hash the local build; that is what stops a broken upload from shipping a
  cask that fails checksum on every user's machine. A 404 there means the
  GitHub release step was skipped.

## Building and testing

From `NativeApp/`:

```bash
xcodegen generate   # required after adding or removing any file
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
```

`QuotaBarUITests` hangs in headless environments; that is pre-existing and
unrelated to any change you make. Always scope test runs with
`-only-testing:QuotaBarTests`.

## Conventions

- Swift 6 strict concurrency (`complete`); macOS 13 deployment target; **no
  third-party dependencies** beyond Sparkle.
- The app opens other tools' files **read-only** and never writes, renames or
  deletes them. This is a promise printed on the public website and guarded by
  `QuotaBarTests/Context/ContextSafetyTests.swift`.
- Estimated figures are marked `~`; measured ones are not. Do not blur the two.
- Commit as `bbastia <biswajitbastia2@gmail.com>`. **Never** add an AI
  `Co-Authored-By` trailer or "Generated with" line.
- Several agent sessions work in this repo concurrently. Check `git status` and
  `git branch --show-current` before assuming which branch you are on, and
  prefer a feature branch over committing directly to `main`.
