#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Source artwork, inside NativeApp so the app depends on nothing outside it.
REPO_ASSETS="${SCRIPT_DIR}/../Artwork"
SOURCE_ICON="${REPO_ASSETS}/llm-usage-icon.png"
OUTDIR="${SCRIPT_DIR}/../LLMUsage/Resources/Assets.xcassets/AppIcon.appiconset"

if [[ ! -f "$SOURCE_ICON" ]]; then
  echo "error: source icon not found at $SOURCE_ICON" >&2
  exit 1
fi

mkdir -p "$OUTDIR"

for px in 16 32 64 128 256 512 1024; do
  sips -z "$px" "$px" "$SOURCE_ICON" --out "${OUTDIR}/icon_${px}.png" >/dev/null
done

PROVIDER_LOGOS_ROOT="${SCRIPT_DIR}/../LLMUsage/Resources/Assets.xcassets/ProviderLogos"
for name in claude codex gemini grok; do
  dest="${PROVIDER_LOGOS_ROOT}/${name}.imageset"
  mkdir -p "$dest"
  for size in 14 26; do
    src="${REPO_ASSETS}/logos/${name}-${size}.png"
    if [[ ! -f "$src" ]]; then
      echo "error: provider logo not found at $src" >&2
      exit 1
    fi
    cp "$src" "${dest}/${name}-${size}.png"
  done
done

MENUBAR_SRC="${REPO_ASSETS}/llm-usage-menubar-template.png"
MENUBAR_DEST_DIR="${SCRIPT_DIR}/../LLMUsage/Resources/Assets.xcassets/MenuBarIcon.imageset"
if [[ ! -f "$MENUBAR_SRC" ]]; then
  echo "error: menu bar icon not found at $MENUBAR_SRC" >&2
  exit 1
fi
mkdir -p "$MENUBAR_DEST_DIR"
cp "$MENUBAR_SRC" "${MENUBAR_DEST_DIR}/llm-usage-menubar-template.png"

echo "Generated app icons, provider logos, and menu bar icon."
