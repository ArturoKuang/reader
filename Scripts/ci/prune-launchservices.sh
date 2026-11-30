#!/bin/bash
# prune-launchservices.sh: drop LaunchServices records left by isolated test launches.
#
# Each isolated launch copies Reader.app into a scratch folder, and launching it registers that
# copy with LaunchServices. Deleting the folder leaves the record behind. On the CI Mac mini ~1,750
# stale records built up in one day, and app.launch p50 rose from 295 ms to 366 ms with them.
#
# Only records for a Reader.app that no longer exists on disk and lived under a temp root
# (/private/tmp or /private/var/folders) are removed. Live scratch copies of parallel workers, the
# user's ~/Applications/Reader.app, and build products are never touched.
#
# Usage:
#   Scripts/ci/prune-launchservices.sh [--dry-run]
#
# Works with macOS bash 3.2.
set -uo pipefail

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

if [ ! -x "$LSREGISTER" ]; then
  echo "prune-launchservices: lsregister not found, skipping"
  exit 0
fi

total=0
pruned=0
while IFS= read -r path; do
  total=$((total + 1))
  case "$path" in
    /private/tmp/*/Reader.app|/private/var/folders/*/Reader.app) ;;
    *) continue ;;
  esac
  [ -e "$path" ] && continue
  pruned=$((pruned + 1))
  if [ "$DRY_RUN" -eq 0 ]; then
    "$LSREGISTER" -u "$path" >/dev/null 2>&1 || true
  fi
done < <("$LSREGISTER" -dump 2>/dev/null \
  | sed -nE 's/^path:[[:space:]]+(.*Reader\.app)([[:space:]]+\(0x[0-9a-f]+\))?$/\1/p' \
  | sort -u)

verb="removed"
[ "$DRY_RUN" -eq 1 ] && verb="would remove"
echo "prune-launchservices: $verb $pruned stale scratch Reader.app records ($total Reader.app records seen)"
