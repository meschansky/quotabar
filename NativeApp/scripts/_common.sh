#!/usr/bin/env bash
# Shared helpers for release scripts. Source this file; do not execute it.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$SCRIPT_DIR/.."
REPO_ROOT="$SCRIPT_DIR/../.."
BUILD_DIR="$REPO_ROOT/build"

die() {
  echo "error: $*" >&2
  exit 1
}

require_var() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    die "required environment variable is unset or empty: $name"
  fi
}

require_file() {
  local path="$1"
  if [[ ! -f "$path" ]]; then
    die "required file not found: $path"
  fi
}

require_semver() {
  local version="$1"
  if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    die "VERSION must be semver (X.Y.Z): $version"
  fi
}

require_numeric() {
  local build_number="$1"
  if [[ ! "$build_number" =~ ^[0-9]+$ ]]; then
    die "BUILD_NUMBER must be numeric: $build_number"
  fi
}

require_clean_worktree() {
  local dirty
  dirty="$(git -C "$REPO_ROOT" status --porcelain)"
  if [[ -n "$dirty" ]]; then
    echo "error: worktree is not clean; offending paths:" >&2
    echo "$dirty" >&2
    exit 1
  fi
}
