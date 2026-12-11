#!/bin/bash
# ensure-xcodeproj.sh: generate Reader.xcodeproj using xcodegen's spec/source cache.
# Avoids rewriting project.pbxproj mtime when project.yml and source lists are unchanged,
# so Xcode does not invalidate SwiftPM resolution or incremental build graphs across steps.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CACHE_DIR="${READER_BUILD_DIR:-$ROOT/build}"
mkdir -p "$CACHE_DIR"
CACHE_KEY="$(printf '%s' "$ROOT" | shasum -a 256 | awk '{print substr($1,1,12)}')"
CACHE_FILE="$CACHE_DIR/.xcodegen-${CACHE_KEY}.cache"

if [ ! -f "$ROOT/Reader.xcodeproj/project.pbxproj" ]; then
  rm -f "$CACHE_FILE"
fi

RESOLVED_REL="Reader.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
RESOLVED_SRC="$ROOT/$RESOLVED_REL"
RESOLVED_TMP=""
if [ -f "$RESOLVED_SRC" ]; then
  RESOLVED_TMP="$(mktemp "${TMPDIR:-/tmp}/reader-pkg-resolved.XXXXXX")"
  cp "$RESOLVED_SRC" "$RESOLVED_TMP"
fi

xcodegen generate \
  --spec "$ROOT/project.yml" \
  --project "$ROOT" \
  --use-cache \
  --cache-path "$CACHE_FILE" \
  --quiet

if [ -n "$RESOLVED_TMP" ]; then
  if [ ! -f "$RESOLVED_SRC" ]; then
    mkdir -p "$(dirname "$RESOLVED_SRC")"
    cp "$RESOLVED_TMP" "$RESOLVED_SRC"
  fi
  rm -f "$RESOLVED_TMP"
fi
