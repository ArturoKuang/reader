#!/bin/bash
# setup-caches.sh: configure persistent runner caches for GitHub Actions workflows.
#
# Reuses pre-installed tools and persistent build/package caches outside the git checkout
# (under ~/ci/reader-cache when writable, else $RUNNER_TEMP/reader-cache) so actions/checkout
# does not wipe FluidAudio DerivedData, SwiftPM .build caches, Tier L corpus, spec-venv, or
# lockfile-matched apps/mobile/node_modules between runs.
#
# Usage:
#   Scripts/ci/setup-caches.sh [--skip-mobile] [--skip-spec] [--skip-swift]
#
# Works with macOS bash 3.2.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SKIP_MOBILE=0
SKIP_SPEC=0
SKIP_SWIFT=0

while [ $# -gt 0 ]; do
  case "$1" in
    --skip-mobile) SKIP_MOBILE=1 ;;
    --skip-spec) SKIP_SPEC=1 ;;
    --skip-swift) SKIP_SWIFT=1 ;;
    -h|--help)
      sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "setup-caches.sh: unknown option: $1" >&2
      exit 2
      ;;
  esac
  shift
done

emit_env() {
  local key="$1" val="$2"
  export "$key=$val"
  if [ -n "${GITHUB_ENV:-}" ]; then
    printf '%s=%s\n' "$key" "$val" >> "$GITHUB_ENV"
  fi
}

emit_path() {
  local dir="$1"
  [ -d "$dir" ] || return 0
  case ":$PATH:" in *":$dir:"*) ;; *) PATH="$dir:$PATH" ;; esac
  if [ -n "${GITHUB_PATH:-}" ]; then
    printf '%s\n' "$dir" >> "$GITHUB_PATH"
  fi
}

# 1. Toolchain PATH
emit_path "/opt/homebrew/bin"
emit_path "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home/bin"
emit_path "/Volumes/T9/ci/tools/bin"

# 2. Persistent cache root (internal SSD ~/ci/reader-cache avoids both checkout wipes and
#    removable-volume TCC prompts).
if [ -n "${READER_CI_CACHE_ROOT:-}" ]; then
  CACHE_ROOT="$READER_CI_CACHE_ROOT"
elif [ -d "$HOME/ci" ] && [ -w "$HOME/ci" ]; then
  CACHE_ROOT="$HOME/ci/reader-cache"
else
  CACHE_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/reader-cache"
fi
mkdir -p "$CACHE_ROOT"

if [ "$SKIP_SWIFT" = 0 ]; then
  DERIVED_DIR="$CACHE_ROOT/derived"
  RELEASE_DERIVED_DIR="$CACHE_ROOT/release-derived"
  SOURCE_PKGS_DIR="$CACHE_ROOT/source-packages"
  SWIFTPM_DIR="$CACHE_ROOT/swiftpm"
  CORPUS_DIR="$CACHE_ROOT/corpus"
  mkdir -p "$DERIVED_DIR" "$RELEASE_DERIVED_DIR" "$SOURCE_PKGS_DIR" "$SWIFTPM_DIR" "$CORPUS_DIR"
  emit_env "READER_BUILD_DIR" "$DERIVED_DIR"
  emit_env "READER_RELEASE_DERIVED_DIR" "$RELEASE_DERIVED_DIR"
  emit_env "READER_SOURCE_PACKAGES_DIR" "$SOURCE_PKGS_DIR"
  emit_env "READER_SWIFTPM_CACHE" "$SWIFTPM_DIR"
  emit_env "READER_CORPUS_DIR" "$CORPUS_DIR"
  echo "cache[swift]:  derived=$DERIVED_DIR releaseDerived=$RELEASE_DERIVED_DIR sourcePackages=$SOURCE_PKGS_DIR swiftpm=$SWIFTPM_DIR corpus=$CORPUS_DIR"
fi

# TLC scratch dir (prefer writable T9 SSD if accessible, else local cache root).
if [ -d "/Volumes/T9/ci" ] && [ -w "/Volumes/T9/ci" ] && mkdir -p /Volumes/T9/ci/tlc 2>/dev/null; then
  emit_env "CI_SSD_ROOT" "/Volumes/T9/ci"
  emit_env "TLC_META_ROOT" "/Volumes/T9/ci/tlc"
else
  mkdir -p "$CACHE_ROOT/tlc"
  emit_env "TLC_META_ROOT" "$CACHE_ROOT/tlc"
fi

NPM_CACHE_DIR="$CACHE_ROOT/npm-cache"
MOBILE_CACHE_DIR="$CACHE_ROOT/mobile-cache"
mkdir -p "$NPM_CACHE_DIR" "$MOBILE_CACHE_DIR"
emit_env "npm_config_cache" "$NPM_CACHE_DIR"
emit_env "READER_MOBILE_CACHE_DIR" "$MOBILE_CACHE_DIR"

# 3. Pre-installed Python spec-venv reuse (fallback: create once in $CACHE_ROOT/spec-venv).
if [ "$SKIP_SPEC" = 0 ]; then
  SPEC_PY=""
  for candidate in \
    "${READER_SPEC_PYTHON:-}" \
    "$HOME/ci/tools/spec-venv/bin/python" \
    "$CACHE_ROOT/spec-venv/bin/python"; do
    [ -n "$candidate" ] && [ -x "$candidate" ] || continue
    if "$candidate" -c 'import jsonschema, referencing, openapi_spec_validator, yaml' 2>/dev/null; then
      SPEC_PY="$candidate"
      echo "cache[spec]:   HIT ($SPEC_PY)"
      break
    fi
  done
  if [ -z "$SPEC_PY" ]; then
    VENV_DIR="$CACHE_ROOT/spec-venv"
    echo "cache[spec]:   MISS -> creating $VENV_DIR"
    python3 -m venv "$VENV_DIR"
    "$VENV_DIR/bin/python" -m pip install --quiet --disable-pip-version-check \
      jsonschema referencing openapi-spec-validator pyyaml
    SPEC_PY="$VENV_DIR/bin/python"
  fi
  emit_env "READER_SPEC_PYTHON" "$SPEC_PY"
fi

# 4. Lockfile-hashed apps/mobile/node_modules reuse (0s in-place hit when checkout preserves
#    node_modules via `git clean -fdx -e apps/mobile/node_modules`; 6s warm npm_config_cache on miss).
if [ "$SKIP_MOBILE" = 0 ] && [ -f "$ROOT/apps/mobile/package-lock.json" ]; then
  LOCK_HASH="$(shasum -a 256 "$ROOT/apps/mobile/package-lock.json" | awk '{print $1}')"
  NODE_MAJOR="$(node -v 2>/dev/null | sed 's/^v\([0-9]*\).*/\1/' || echo unknown)"
  CACHE_KEY="${LOCK_HASH}-node${NODE_MAJOR}"
  NM_TARGET="$ROOT/apps/mobile/node_modules"
  STAMP_FILE="$NM_TARGET/.reader-cache-key"

  if [ -d "$NM_TARGET" ] && [ -f "$STAMP_FILE" ] && [ "$(cat "$STAMP_FILE")" = "$CACHE_KEY" ]; then
    echo "cache[mobile]: HIT ($CACHE_KEY) -> reusing apps/mobile/node_modules in place"
  else
    echo "cache[mobile]: MISS ($CACHE_KEY) -> running npm ci"
    rm -rf "$NM_TARGET"
    npm ci --prefix "$ROOT/apps/mobile" --no-audit --no-fund
    printf '%s\n' "$CACHE_KEY" > "$STAMP_FILE"
  fi
fi

# Stale LaunchServices records from isolated scratch launches slow every cold launch (perf app.launch).
# IsolatedLauncher and e2e.sh unregister on exit, so throttle full lsregister -dump sweeps to once
# every 15 minutes (override via READER_LS_PRUNE_INTERVAL_SEC=0 to force immediately).
LS_PRUNE_STAMP="$CACHE_ROOT/.ls-prune-stamp"
LS_PRUNE_INTERVAL="${READER_LS_PRUNE_INTERVAL_SEC:-900}"
NOW_EPOCH="$(date +%s)"
LAST_PRUNE=0
if [ -f "$LS_PRUNE_STAMP" ]; then
  LAST_PRUNE="$(cat "$LS_PRUNE_STAMP" 2>/dev/null || echo 0)"
fi
if [ "$LS_PRUNE_INTERVAL" -le 0 ] 2>/dev/null || [ $((NOW_EPOCH - LAST_PRUNE)) -ge "$LS_PRUNE_INTERVAL" ]; then
  if "$ROOT/Scripts/ci/prune-launchservices.sh"; then
    printf '%s\n' "$NOW_EPOCH" > "$LS_PRUNE_STAMP"
  fi
else
  echo "prune-launchservices: skipped (last pruned $((NOW_EPOCH - LAST_PRUNE))s ago, interval=${LS_PRUNE_INTERVAL}s)"
fi
