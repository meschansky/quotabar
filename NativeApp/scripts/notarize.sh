#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

require_var VERSION
require_var NOTARY_PROFILE
require_semver "$VERSION"

DMG_PATH="$BUILD_DIR/LLM-Usage-$VERSION.dmg"
require_file "$DMG_PATH"

echo "==> Submitting DMG for notarization"
NOTARY_OUTPUT="$(xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait)"
echo "$NOTARY_OUTPUT"
if [[ "$NOTARY_OUTPUT" == *Invalid* ]] || [[ "$NOTARY_OUTPUT" == *Rejected* ]]; then
  die "notarization failed: output contains Invalid or Rejected"
fi

echo "==> Stapling notarization ticket"
xcrun stapler staple "$DMG_PATH"

echo "==> Validating staple"
xcrun stapler validate "$DMG_PATH"

echo "==> Assessing Gatekeeper signature"
spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG_PATH"

echo "==> Notarization succeeded: $DMG_PATH"
