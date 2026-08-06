#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

require_var VERSION
require_var NOTARY_PROFILE "\
  This project already has a stored notarytool credential. Source the release
  variables instead of creating one:

      set -a && source ~/.config/quotabar/release.env && set +a

  The profile is named 'QuotaBar' (case-sensitive). Do NOT run
  'notarytool store-credentials' and do NOT ask the user for an app-specific
  password — Apple shows one only at creation, so it cannot be retyped, and a
  replacement revokes the working credential. Run
  NativeApp/scripts/preflight.sh to see what actually exists."
require_semver "$VERSION"

DMG_PATH="$BUILD_DIR/QuotaBar-$VERSION.dmg"
require_file "$DMG_PATH"

echo "==> Submitting DMG for notarization"
NOTARY_OUTPUT="$(xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait)"
echo "$NOTARY_OUTPUT"
if [[ "$NOTARY_OUTPUT" == *Invalid* ]] || [[ "$NOTARY_OUTPUT" == *Rejected* ]]; then
  die "notarization failed: output contains Invalid or Rejected"
fi

echo "==> Stapling notarization ticket to the DMG"
xcrun stapler staple "$DMG_PATH"

echo "==> Validating DMG staple"
xcrun stapler validate "$DMG_PATH"

# The app bundle needs its own ticket, not just the DMG's.
#
# Sparkle ships a zip of this bundle and never the DMG, so an in-app update
# delivers whatever is stapled here. An unstapled app still passes every local
# check, because `spctl` accepts it after asking Apple over the network — so the
# failure surfaces only for someone updating offline, who is also the person
# least able to diagnose it. Two releases shipped this way before it was caught
# by hand, which is why it is scripted rather than remembered.
APP_PATH="$BUILD_DIR/QuotaBar.app"
require_file "$APP_PATH"

echo "==> Stapling notarization ticket to the app bundle"
xcrun stapler staple "$APP_PATH"

echo "==> Validating app staple"
xcrun stapler validate "$APP_PATH"

echo "==> Assessing Gatekeeper signature"
spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG_PATH"

echo "==> Notarization succeeded: $DMG_PATH (DMG and app bundle both stapled)"
