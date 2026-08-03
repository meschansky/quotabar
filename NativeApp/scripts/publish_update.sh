#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

require_var VERSION
require_var UPDATE_BASE_URL
require_var SPARKLE_PRIVATE_KEY_FILE
require_semver "$VERSION"
require_file "$BUILD_DIR/LLM Usage.app"
require_file "$SPARKLE_PRIVATE_KEY_FILE"

echo "==> Ensuring private key is outside the repository"
KEY_REALPATH="$(cd "$(dirname "$SPARKLE_PRIVATE_KEY_FILE")" && pwd)/$(basename "$SPARKLE_PRIVATE_KEY_FILE")"
REPO_REALPATH="$(cd "$REPO_ROOT" && pwd)"
if [[ "$KEY_REALPATH" == "$REPO_REALPATH"/* ]]; then
  die "SPARKLE_PRIVATE_KEY_FILE must not live inside the repository (got $KEY_REALPATH under $REPO_REALPATH); the private key must never be committed"
fi

ZIP_PATH="$BUILD_DIR/LLM-Usage-$VERSION.zip"
PUBLISH_DIR="$BUILD_DIR/publish"

echo "==> Creating zip of app"
ditto -c -k --keepParent "$BUILD_DIR/LLM Usage.app" "$ZIP_PATH"

echo "==> Preparing publish directory"
rm -rf "$PUBLISH_DIR"
mkdir -p "$PUBLISH_DIR"
cp "$ZIP_PATH" "$PUBLISH_DIR/"

echo "==> Locating generate_appcast"
GENERATE_APPCAST=""
if [[ -n "${SPARKLE_BIN:-}" ]]; then
  if [[ -x "$SPARKLE_BIN/generate_appcast" ]]; then
    GENERATE_APPCAST="$SPARKLE_BIN/generate_appcast"
  fi
fi
if [[ -z "$GENERATE_APPCAST" ]]; then
  GENERATE_APPCAST="$(find "$HOME/Library/Developer/Xcode/DerivedData" -type f -name generate_appcast -perm -111 2>/dev/null | head -1 || true)"
fi
if [[ -z "$GENERATE_APPCAST" ]]; then
  die "generate_appcast not found; set SPARKLE_BIN to the directory containing it, or ensure Sparkle is built under ~/Library/Developer/Xcode/DerivedData"
fi
echo "Using: $GENERATE_APPCAST"

echo "==> Generating appcast"
"$GENERATE_APPCAST" \
  --ed-key-file "$SPARKLE_PRIVATE_KEY_FILE" \
  --download-url-prefix "$UPDATE_BASE_URL/" \
  "$PUBLISH_DIR"

APPCAST="$PUBLISH_DIR/appcast.xml"
echo "==> Verifying appcast"
if [[ ! -f "$APPCAST" ]]; then
  die "appcast.xml was not generated at $APPCAST"
fi
if ! grep -q 'sparkle:edSignature' "$APPCAST"; then
  die "appcast.xml is missing sparkle:edSignature"
fi

echo "==> Upload these two files:"
echo "  $PUBLISH_DIR/LLM-Usage-$VERSION.zip"
echo "  $APPCAST"
echo "WARNING: The Sparkle private key must never be committed to the repository."
