#!/bin/bash
# setup-caches.sh: configure persistent runner caches for GitHub Actions workflows.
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
      sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *)
      echo "setup-caches.sh: unknown option: $1" >&2
      exit 2 ;;
  esac
  shift
done

emit_env() {
  local key="$1" val="$2"
  export "$key=$val"
  if [ -n "${GITHUB_ENV:-}" ]; then printf '%s=%s\n' "$key" "$val" >> "$GITHUB_ENV"; fi
}

emit_path() {
  local dir="$1"
  [ -d "$dir" ] || return 0
  case ":$PATH:" in *":$dir:"*) ;; *) PATH="$dir:$PATH" ;; esac
  if [ -n "${GITHUB_PATH:-}" ]; then printf '%s\n' "$dir" >> "$GITHUB_PATH"; fi
}

emit_path "/opt/homebrew/bin"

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
  mkdir -p "$DERIVED_DIR" "$RELEASE_DERIVED_DIR" "$SOURCE_PKGS_DIR" "$SWIFTPM_DIR"
  SWIFT_DEPS_KEY="$(cat \
    "$ROOT/Packages/ReaderCore/Package.swift" \
    "$ROOT/Packages/ReaderSync/Package.swift" \
    "$ROOT/Packages/ReaderKokoro/Package.swift" \
    "$ROOT/Packages/ReaderTestSupport/Package.swift" 2>/dev/null | shasum -a 256 | awk '{print $1}')"
  SWIFT_DEPS_STAMP="$SOURCE_PKGS_DIR/.reader-swift-deps-key"
  if [ ! -f "$SWIFT_DEPS_STAMP" ] || [ "$(cat "$SWIFT_DEPS_STAMP" 2>/dev/null || true)" != "$SWIFT_DEPS_KEY" ]; then
    echo "cache[swift]:  deps changed ($SWIFT_DEPS_KEY) -> clearing stale source-packages checkouts"
    rm -rf "$SOURCE_PKGS_DIR/checkouts" "$SOURCE_PKGS_DIR/workspace-state.json"
    printf '%s\n' "$SWIFT_DEPS_KEY" > "$SWIFT_DEPS_STAMP"
  fi
  emit_env "READER_BUILD_DIR" "$DERIVED_DIR"
  emit_env "READER_RELEASE_DERIVED_DIR" "$RELEASE_DERIVED_DIR"
  emit_env "READER_SOURCE_PACKAGES_DIR" "$SOURCE_PKGS_DIR"
  emit_env "READER_SWIFTPM_CACHE" "$SWIFTPM_DIR"
  echo "cache[swift]:  derived=$DERIVED_DIR releaseDerived=$RELEASE_DERIVED_DIR sourcePackages=$SOURCE_PKGS_DIR swiftpm=$SWIFTPM_DIR"
fi

NPM_CACHE_DIR="$CACHE_ROOT/npm-cache"
MOBILE_CACHE_DIR="$CACHE_ROOT/mobile-cache"
mkdir -p "$NPM_CACHE_DIR" "$MOBILE_CACHE_DIR"
emit_env "npm_config_cache" "$NPM_CACHE_DIR"
emit_env "READER_MOBILE_CACHE_DIR" "$MOBILE_CACHE_DIR"

if [ "$SKIP_SPEC" = 0 ]; then
  SPEC_PY=""
  for candidate in \
    "${READER_SPEC_PYTHON:-}" \
    "${RUNNER_SPEC_PYTHON:-$HOME/ci/tools/spec-venv/bin/python}" \
    "$CACHE_ROOT/spec-venv/bin/python"; do
    [ -n "$candidate" ] && [ -x "$candidate" ] || continue
    if "$candidate" -c 'import jsonschema, referencing' 2>/dev/null; then
      SPEC_PY="$candidate"
      echo "cache[spec]:   HIT ($SPEC_PY)"
      break
    fi
  done
  if [ -z "$SPEC_PY" ]; then
    VENV_DIR="$CACHE_ROOT/spec-venv"
    echo "cache[spec]:   MISS -> creating $VENV_DIR"
    python3 -m venv "$VENV_DIR"
    "$VENV_DIR/bin/python" -m pip install --quiet --disable-pip-version-check jsonschema referencing
    SPEC_PY="$VENV_DIR/bin/python"
  fi
  emit_env "READER_SPEC_PYTHON" "$SPEC_PY"
fi

if [ "$SKIP_MOBILE" = 0 ] && [ -f "$ROOT/apps/mobile/package-lock.json" ]; then
  LOCK_HASH="$(shasum -a 256 "$ROOT/apps/mobile/package-lock.json" | awk '{print $1}')"
  NODE_MAJOR="$(node -v 2>/dev/null | sed 's/^v\([0-9]*\).*/\1/' || echo unknown)"
  CACHE_KEY="${LOCK_HASH}-node${NODE_MAJOR}"
  NM_TARGET="$ROOT/apps/mobile/node_modules"
  STAMP_FILE="$NM_TARGET/.reader-cache-key"

  if [ -d "$NM_TARGET" ] && [ -f "$STAMP_FILE" ] && [ "$(cat "$STAMP_FILE")" = "$CACHE_KEY" ]; then
    echo "cache[mobile]: HIT ($CACHE_KEY) -> reusing apps/mobile/node_modules in place"
    node "$ROOT/apps/mobile/scripts/sync-vendor.mjs"
  else
    echo "cache[mobile]: MISS ($CACHE_KEY) -> running npm ci"
    npm ci --prefix "$ROOT/apps/mobile" --no-audit --no-fund
    printf '%s\n' "$CACHE_KEY" > "$STAMP_FILE"
  fi
fi
