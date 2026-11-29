#!/bin/bash
# e2e.sh: build Debug Reader.app + reader-flow once and run Mac E2E YAML flows.
#
#   Scripts/e2e.sh                               # default: PR-tagged flows (--include-tags pr)
#   Scripts/e2e.sh Tests/E2E/flows/smoke.yaml    # run one flow file
#   Scripts/e2e.sh --include-tags full           # run full-tagged flows
#
# Honors READER_BUILD_DIR, READER_SOURCE_PACKAGES_DIR, and READER_SWIFTPM_CACHE when set
# (for persistent CI caches), plus READER_E2E_APP to reuse an already-built Debug Reader.app.
# Full failure evidence and JUnit XML go to $READER_CHECK_LOG_DIR/e2e/
# (default $TMPDIR/reader-check/e2e/).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

for tool in xcodegen xcodebuild swift codesign; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: $tool is required" >&2
    exit 1
  fi
done

TMP_ROOT="${TMPDIR:-/tmp}"; TMP_ROOT="${TMP_ROOT%/}"
LOG_DIR="${READER_CHECK_LOG_DIR:-$TMP_ROOT/reader-check}"
E2E_LOG_DIR="$LOG_DIR/e2e"
mkdir -p "$E2E_LOG_DIR"

if [[ -n "${READER_BUILD_DIR:-}" ]]; then
  BUILD_ROOT="$READER_BUILD_DIR"
else
  BUILD_ROOT="$ROOT/build/e2e"
fi
XCODE_PKG_ARGS=()
if [[ -n "${READER_SOURCE_PACKAGES_DIR:-}" ]]; then
  XCODE_PKG_ARGS=(-clonedSourcePackagesDirPath "$READER_SOURCE_PACKAGES_DIR")
fi
SWIFT_SCRATCH_ARGS=()
if [[ -n "${READER_SWIFTPM_CACHE:-}" ]]; then
  SWIFT_SCRATCH_ARGS=(--scratch-path "$READER_SWIFTPM_CACHE/ReaderE2E")
fi

STAMP="$(date +%Y%m%d-%H%M%S)-$$"
BUNDLE_ID="com.reader.Reader.e2e.${STAMP}"
APP="${READER_E2E_APP:-}"
BUILT_APP=0
STAGED_APP_DIR=""

cleanup() {
  local rc=$?
  if [[ -n "$APP" && -d "$APP" ]] && [[ "$BUILT_APP" -eq 1 || -n "$STAGED_APP_DIR" ]]; then
    local lsreg="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    if [[ -x "$lsreg" ]]; then
      "$lsreg" -u "$APP" >/dev/null 2>&1 || true
    fi
  fi
  if [[ -n "$STAGED_APP_DIR" && -d "$STAGED_APP_DIR" ]]; then
    rm -rf "$STAGED_APP_DIR"
  fi
  exit "$rc"
}
trap cleanup EXIT

if [[ -n "$APP" && -x "$APP/Contents/MacOS/Reader" ]]; then
  # Reuse an already-built Debug Reader.app by cloning it on APFS, stamping a unique bundle ID,
  # and signing with ReaderDebug.entitlements (adds get-task-allow for /usr/bin/leaks).
  STAGED_APP_DIR="$(mktemp -d "/private/tmp/reader-e2e-app-${STAMP}-XXXX")"
  STAGED_APP="$STAGED_APP_DIR/Reader.app"
  cp -cR "$APP" "$STAGED_APP" 2>/dev/null || cp -R "$APP" "$STAGED_APP"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$STAGED_APP/Contents/Info.plist"
  codesign --force --options runtime \
    --entitlements "$ROOT/App/Reader/ReaderDebug.entitlements" \
    --sign "-" "$STAGED_APP"
  APP="$STAGED_APP"
  echo "==> [e2e] reused prebuilt Debug Reader.app (staged bundle id: $BUNDLE_ID)"
else
  echo "==> [e2e] ensuring Reader.xcodeproj"
  "$ROOT/Scripts/ci/ensure-xcodeproj.sh"

  echo "==> [e2e] building Debug Reader.app (bundle id: $BUNDLE_ID)"
  xcodebuild \
    -project "$ROOT/Reader.xcodeproj" \
    -scheme Reader \
    -configuration Debug \
    -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "$BUILD_ROOT" \
    ${XCODE_PKG_ARGS[@]+"${XCODE_PKG_ARGS[@]}"} \
    PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY=- \
    OTHER_CODE_SIGN_FLAGS="--options=runtime" \
    build

  APP="$BUILD_ROOT/Build/Products/Debug/Reader.app"
  if [[ ! -x "$APP/Contents/MacOS/Reader" ]]; then
    echo "error: built Debug Reader.app missing at $APP" >&2
    exit 1
  fi
  BUILT_APP=1

  # Re-sign with ReaderDebug.entitlements (adds com.apple.security.get-task-allow so
  # /usr/bin/leaks can inspect the Debug process; Release entitlements are untouched).
  codesign --force --options runtime \
    --entitlements "$ROOT/App/Reader/ReaderDebug.entitlements" \
    --sign "-" "$APP"
fi

echo "==> [e2e] building reader-flow"
swift build --package-path "$ROOT/Packages/ReaderE2E" \
  ${SWIFT_SCRATCH_ARGS[@]+"${SWIFT_SCRATCH_ARGS[@]}"} \
  --product reader-flow
FLOW_BIN_DIR="$(swift build --package-path "$ROOT/Packages/ReaderE2E" \
  ${SWIFT_SCRATCH_ARGS[@]+"${SWIFT_SCRATCH_ARGS[@]}"} \
  --show-bin-path)"
FLOW_BIN="$FLOW_BIN_DIR/reader-flow"
if [[ ! -x "$FLOW_BIN" ]]; then
  echo "error: reader-flow binary missing at $FLOW_BIN" >&2
  exit 1
fi

FLOW_TARGET="$ROOT/Tests/E2E/flows"
EXTRA_ARGS=(--include-tags pr --exclude-tags perf)
if [[ $# -gt 0 ]]; then
  if [[ "$1" != -* ]]; then
    FLOW_TARGET="$1"
    shift
    EXTRA_ARGS=("$@")
  else
    EXTRA_ARGS=("$@")
  fi
fi

HAS_JOBS_FLAG=0
HAS_LEAKS_FLAG=0
for a in "${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}"; do
  [[ "$a" == "--jobs" ]] && HAS_JOBS_FLAG=1
  [[ "$a" == "--leaks-mode" || "$a" == "--no-leaks" ]] && HAS_LEAKS_FLAG=1
done
if [[ "$HAS_JOBS_FLAG" -eq 0 ]]; then
  EXTRA_ARGS+=(--jobs "${READER_E2E_JOBS:-4}")
fi
if [[ "$HAS_LEAKS_FLAG" -eq 0 && -n "${READER_E2E_LEAKS_MODE:-}" ]]; then
  EXTRA_ARGS+=(--leaks-mode "$READER_E2E_LEAKS_MODE")
fi

echo "==> [e2e] running reader-flow test $FLOW_TARGET ${EXTRA_ARGS[*]:-}"
"$FLOW_BIN" test "$FLOW_TARGET" \
  ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} \
  --app "$APP" \
  --manifest "$ROOT/testdata/corpus/manifest.json" \
  --leaks-allowlist "$ROOT/Tests/E2E/leaks-allowlist.txt" \
  --log-dir "$LOG_DIR" \
  --format junit \
  --output "$E2E_LOG_DIR/junit.xml"
