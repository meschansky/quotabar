#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

require_var VERSION
require_var BUILD_NUMBER
require_var DEVELOPER_ID_APPLICATION
require_var UPDATE_BASE_URL
require_var SPARKLE_PUBLIC_KEY

require_semver "$VERSION"
require_numeric "$BUILD_NUMBER"
require_clean_worktree

echo "==> Running Python tests"
(cd "$REPO_ROOT/python-widget" && python3 test_llm_usage.py)
(cd "$REPO_ROOT/python-widget" && python3 test_llm_panel.py)
(cd "$REPO_ROOT/python-widget" && python3 test_llm_advisor.py)

echo "==> Generating app icons and Xcode project"
bash "$SCRIPT_DIR/generate_app_icons.sh"
(cd "$NATIVE_DIR" && xcodegen generate)

echo "==> Running native unit tests"
xcodebuild test \
  -project "$NATIVE_DIR/LLMUsage.xcodeproj" \
  -scheme LLMUsage \
  -destination 'platform=macOS' \
  -only-testing:LLMUsageTests \
  CODE_SIGNING_ALLOWED=NO

echo "==> Archiving Release build"
mkdir -p "$BUILD_DIR"
xcodebuild archive \
  -project "$NATIVE_DIR/LLMUsage.xcodeproj" \
  -scheme LLMUsage \
  -configuration Release \
  -archivePath "$BUILD_DIR/LLMUsage.xcarchive" \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  UPDATE_BASE_URL="$UPDATE_BASE_URL" \
  SPARKLE_PUBLIC_KEY="$SPARKLE_PUBLIC_KEY" \
  CODE_SIGN_IDENTITY="$DEVELOPER_ID_APPLICATION" \
  CODE_SIGN_STYLE=Manual

echo "==> Exporting archive"
EXPORT_OPTIONS="$BUILD_DIR/ExportOptions.plist"
{
  echo '<?xml version="1.0" encoding="UTF-8"?>'
  echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
  echo '<plist version="1.0">'
  echo '<dict>'
  echo '  <key>method</key>'
  echo '  <string>developer-id</string>'
  echo '  <key>signingStyle</key>'
  echo '  <string>manual</string>'
  if [[ -n "${TEAM_ID:-}" ]]; then
    echo '  <key>teamID</key>'
    echo "  <string>${TEAM_ID}</string>"
  fi
  echo '</dict>'
  echo '</plist>'
} > "$EXPORT_OPTIONS"

xcodebuild -exportArchive \
  -archivePath "$BUILD_DIR/LLMUsage.xcarchive" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -exportPath "$BUILD_DIR"

echo "==> Verifying code signature"
codesign --verify --deep --strict --verbose=2 "$BUILD_DIR/LLM Usage.app"

echo "==> Asserting universal binary (arm64 + x86_64)"
ARCHS_FOUND="$(lipo -archs "$BUILD_DIR/LLM Usage.app/Contents/MacOS/LLM Usage")"
echo "Architectures found: $ARCHS_FOUND"
if [[ ! "$ARCHS_FOUND" =~ arm64 ]] || [[ ! "$ARCHS_FOUND" =~ x86_64 ]]; then
  die "binary is not universal; expected both arm64 and x86_64, got: $ARCHS_FOUND"
fi

echo "==> Build complete: $BUILD_DIR/LLM Usage.app (version $VERSION, build $BUILD_NUMBER)"
