#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

require_var VERSION
require_var DEVELOPER_ID_APPLICATION
require_semver "$VERSION"
require_file "$BUILD_DIR/QuotaBar.app"

DMG_PATH="$BUILD_DIR/QuotaBar-$VERSION.dmg"
STAGING_DIR="$BUILD_DIR/dmg"

echo "==> Preparing DMG staging directory"
if [[ -d "$STAGING_DIR" ]]; then
  rm -rf "$STAGING_DIR"
fi
mkdir -p "$STAGING_DIR"

echo "==> Copying app and Applications symlink"
ditto "$BUILD_DIR/QuotaBar.app" "$STAGING_DIR/QuotaBar.app"
ln -s /Applications "$STAGING_DIR/Applications"

echo "==> Creating DMG"
hdiutil create \
  -volname "QuotaBar" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

echo "==> Signing DMG"
codesign --sign "$DEVELOPER_ID_APPLICATION" --timestamp "$DMG_PATH"

echo "==> Verifying DMG signature"
codesign --verify --verbose=2 "$DMG_PATH"

echo "==> Cleaning staging directory"
rm -rf "$STAGING_DIR"

echo "==> DMG ready: $DMG_PATH"
