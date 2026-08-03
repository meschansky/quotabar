#!/usr/bin/env bash
set -euo pipefail

# Publishes the Homebrew cask for a released version.
#
# Run this AFTER the DMG has been notarised, stapled and uploaded to the GitHub
# release, because it downloads that exact file and hashes it. Hashing the local
# build instead would let a broken upload ship a cask that fails checksum
# verification on every user's machine.
#
#   VERSION=1.0.0 bash NativeApp/scripts/publish_cask.sh
#
# Optional: TAP_DIR (defaults to a fresh clone in a temporary directory),
#           DRY_RUN=1 to write the cask and stop before committing.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/_common.sh"

require_var VERSION
require_semver "$VERSION"

TAP_REPO="${TAP_REPO:-https://github.com/bbastia/homebrew-tap.git}"
DMG_URL="https://github.com/bbastia/quotabar/releases/download/v${VERSION}/QuotaBar-${VERSION}.dmg"
TEMPLATE="$REPO_ROOT/packaging/homebrew/quotabar.rb"
require_file "$TEMPLATE"

echo "==> Downloading the published DMG"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
if ! curl --fail --location --silent --show-error --output "$WORK/QuotaBar.dmg" "$DMG_URL"; then
  die "could not download $DMG_URL — is the GitHub release published and the asset attached?"
fi

echo "==> Verifying it is signed and notarised"
MOUNT="$WORK/mnt"
mkdir -p "$MOUNT"
hdiutil attach -quiet -nobrowse -mountpoint "$MOUNT" "$WORK/QuotaBar.dmg"
trap 'hdiutil detach -quiet "$MOUNT" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT
if ! spctl --assess --type execute "$MOUNT/QuotaBar.app" 2>/dev/null; then
  die "the published app is not accepted by Gatekeeper; do not ship this cask"
fi
hdiutil detach -quiet "$MOUNT"

SHA256="$(shasum -a 256 "$WORK/QuotaBar.dmg" | awk '{print $1}')"
echo "==> sha256 $SHA256"

echo "==> Preparing the tap"
if [[ -n "${TAP_DIR:-}" ]]; then
  require_file "$TAP_DIR/README.md"
else
  TAP_DIR="$WORK/tap"
  git clone --quiet "$TAP_REPO" "$TAP_DIR"
fi
mkdir -p "$TAP_DIR/Casks"

# Only the two release-specific lines differ from the template in this repo,
# which stays the source of truth for everything else.
sed -e "s|^  version \".*\"$|  version \"${VERSION}\"|" \
    -e "s|^  sha256 \".*\"$|  sha256 \"${SHA256}\"|" \
    "$TEMPLATE" > "$TAP_DIR/Casks/quotabar.rb"

grep -q "\"${VERSION}\"" "$TAP_DIR/Casks/quotabar.rb" || die "version substitution failed"
grep -q "\"${SHA256}\"" "$TAP_DIR/Casks/quotabar.rb" || die "sha256 substitution failed"

if command -v brew >/dev/null 2>&1; then
  echo "==> Auditing the cask"
  ruby -c "$TAP_DIR/Casks/quotabar.rb" >/dev/null || die "cask is not valid Ruby"
fi

if [[ "${DRY_RUN:-}" == "1" ]]; then
  echo "==> DRY_RUN: cask written to $TAP_DIR/Casks/quotabar.rb, nothing committed"
  cat "$TAP_DIR/Casks/quotabar.rb"
  exit 0
fi

echo "==> Committing and pushing"
git -C "$TAP_DIR" add Casks/quotabar.rb
git -C "$TAP_DIR" commit -m "quotabar ${VERSION}"
git -C "$TAP_DIR" push

echo "==> Published. Users can now run:"
echo "    brew install --cask bbastia/tap/quotabar"
