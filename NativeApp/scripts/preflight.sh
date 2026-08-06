#!/usr/bin/env bash
set -euo pipefail

# Reports whether this machine can cut a release, before anything is built.
#
# It exists because a session with no project context invented a keychain
# profile name, found nothing, and asked the user to create a replacement
# app-specific password — which would have revoked the working credential.
# Apple shows an app-specific password once and never again, so "just make a
# new one" is not a recoverable action.
#
# Read-only by construction: it never creates, stores, prints or asks for a
# credential. Every check either finds what already exists or says how to look.

# shellcheck source=_common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_common.sh"

# Overridable so the failure branches below can actually be exercised. A check
# whose failure path has never run is not a check — it is a comment that costs
# a process launch.
RELEASE_ENV="${QUOTABAR_RELEASE_ENV:-$HOME/.config/quotabar/release.env}"
FAILURES=0

ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$1"; FAILURES=$((FAILURES + 1)); }
note() { printf '    %s\n' "$1"; }

echo "==> Release environment"
if [[ -f "$RELEASE_ENV" ]]; then
  ok "found $RELEASE_ENV"
  # shellcheck disable=SC1090
  set -a && source "$RELEASE_ENV" && set +a
else
  bad "missing $RELEASE_ENV"
  note "This file holds the release variables and lives outside the repo on"
  note "purpose. Without it nothing below can be checked. Do not recreate the"
  note "credentials it references — ask the user where the file went."
fi

echo "==> Signing identity"
if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]] \
   && security find-identity -v -p codesigning 2>/dev/null \
      | grep -qF "$DEVELOPER_ID_APPLICATION"; then
  ok "$DEVELOPER_ID_APPLICATION"
else
  bad "Developer ID Application certificate not found in the keychain"
  note "List what is available with: security find-identity -v -p codesigning"
  note "A certificate must be installed by the user from developer.apple.com."
fi

echo "==> Notarisation credential"
PROFILE="${NOTARY_PROFILE:-QuotaBar}"
if xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  ok "keychain profile '$PROFILE' authenticates to Apple"
else
  bad "keychain profile '$PROFILE' did not authenticate"
  note "DO NOT run 'notarytool store-credentials' and DO NOT ask the user for"
  note "an app-specific password. Apple shows one only at creation, so it"
  note "cannot be retyped, and generating a replacement revokes the working"
  note "credential. First check the name — it is case-sensitive, and a stored"
  note "profile may exist under different capitalisation. Then ask the user."
fi

echo "==> Sparkle signing key"
if [[ -n "${SPARKLE_PRIVATE_KEY_FILE:-}" && -f "${SPARKLE_PRIVATE_KEY_FILE}" ]]; then
  ok "private key present at $SPARKLE_PRIVATE_KEY_FILE"
  case "$(cd "$(dirname "$SPARKLE_PRIVATE_KEY_FILE")" && pwd)" in
    "$(cd "$REPO_ROOT" && pwd)"*)
      bad "the Sparkle private key is inside the repository and must never be committed" ;;
  esac
else
  bad "Sparkle private key missing (SPARKLE_PRIVATE_KEY_FILE)"
  note "Without it, publish_update.sh cannot sign the appcast and existing"
  note "installs will not update. The key is not recoverable — if it is truly"
  note "lost, that is a user decision, not something to regenerate silently."
fi

echo "==> Tooling"
for tool in xcodegen gh; do
  if command -v "$tool" >/dev/null 2>&1; then
    ok "$tool"
  else
    bad "$tool not on PATH"
  fi
done

echo
if [[ "$FAILURES" -eq 0 ]]; then
  echo "Ready to release. Use the profile name '$PROFILE'; nothing needs creating."
else
  die "$FAILURES check(s) failed — resolve them before building. Do not work around a missing credential by creating a new one."
fi
