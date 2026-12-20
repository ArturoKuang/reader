#!/bin/bash
# apptest.sh: run hosted macOS app integration + deallocation tests (spec §7.4 & §7.9.1).
#
# Uses Scripts/lib/isolate.sh for complete isolation under /private/tmp with a unique
# PRODUCT_BUNDLE_IDENTIFIER and READER_TEST_MODE=1. Any extra arguments are forwarded
# to xcodebuild test (e.g. -only-testing:ReaderAppTests/IsolationTests).
# Works with macOS's bash 3.2.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=Scripts/lib/isolate.sh
. "$ROOT/Scripts/lib/isolate.sh"

for tool in xcodegen xcodebuild codesign; do
  if ! command -v "$tool" >/dev/null; then
    echo "error: $tool is required" >&2
    exit 1
  fi
done

reader_iso_init apptest
if [ -n "${READER_BUILD_DIR:-}" ]; then
  DERIVED="$READER_BUILD_DIR"
else
  DERIVED="$ROOT/build"
fi
XCODE_PKG_ARGS=()
if [ -n "${READER_SOURCE_PACKAGES_DIR:-}" ]; then
  XCODE_PKG_ARGS=(-clonedSourcePackagesDirPath "$READER_SOURCE_PACKAGES_DIR")
  if [ -d "$READER_SOURCE_PACKAGES_DIR/checkouts" ] && \
     [ -f "$ROOT/Reader.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" ]; then
    XCODE_PKG_ARGS+=(-onlyUsePackageVersionsFromResolvedFile)
  fi
fi
APP_BUNDLE="$DERIVED/Build/Products/Debug/Reader.app"
ORIG_BUNDLE_ID=""
cleanup() {
  local rc=$?
  if [ -d "$APP_BUNDLE" ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
      -u "$APP_BUNDLE" >/dev/null 2>&1 || true
    # Restore both the identifier and the signature for subsequent smoke tests and builds.
    if [ -n "$ORIG_BUNDLE_ID" ] && [ -f "$APP_BUNDLE/Contents/Info.plist" ]; then
      /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ORIG_BUNDLE_ID" "$APP_BUNDLE/Contents/Info.plist" >/dev/null || rc=$?
      codesign --force --options runtime --entitlements "$ROOT/App/Reader/ReaderDebug.entitlements" \
        --sign - "$APP_BUNDLE" || rc=$?
    fi
  fi
  reader_iso_finish "$rc" || rc=$?
  exit "$rc"
}
trap cleanup EXIT

CHECK_LOG_DIR="${READER_CHECK_LOG_DIR:-$ROOT/build/reader-check}"
ARTIFACT_DIR="${READER_APPTEST_ARTIFACT_DIR:-$CHECK_LOG_DIR/apptest}"

mkdir -p "$ARTIFACT_DIR"

export READER_TEST_MODE=1
export READER_QA_ROOT="$READER_ISO_SCRATCH"
export READER_QA_SUPPORT="$READER_ISO_SUPPORT"
export READER_QA_CACHES="$READER_ISO_CACHES"
export READER_TEST_SIGNALS="$READER_ISO_SCRATCH/signals.jsonl"
export READER_REPO_ROOT="$ROOT"
export READER_APPTEST_ARTIFACT_DIR="$ARTIFACT_DIR"
export READER_ISO_HOME
export READER_ISO_TMP="${READER_ISO_TMP}/"
export READER_QA_PER_PID=1

if [ "${READER_APPTEST_SKIP_BUILD:-0}" = "1" ] && [ -x "$APP_BUNDLE/Contents/MacOS/Reader" ] && [ -d "$APP_BUNDLE/Contents/PlugIns/ReaderAppTests.xctest" ]; then
  echo "==> [apptest] reusing prebuilt ReaderTests products (isolated runtime bundle id: $READER_ISO_BUNDLE_ID)"
else
  echo "==> [apptest] ensuring Reader.xcodeproj"
  "$ROOT/Scripts/ci/ensure-xcodeproj.sh"

  # Build with stable project.yml bundle IDs (matching check.sh app) so Xcode never invalidates
  # ReaderCore/ReaderSync/ReaderKokoro frameworks inside shared DerivedData across runs.
  # Isolate cfprefsd/UserDefaults by stamping READER_ISO_BUNDLE_ID into Reader.app/Contents/Info.plist
  # right before codesign and restoring it in cleanup().
  echo "==> [apptest] building ReaderTests (isolated runtime bundle id: $READER_ISO_BUNDLE_ID)"
  xcodebuild \
    -project "$ROOT/Reader.xcodeproj" \
    -scheme ReaderTests \
    -configuration Debug \
    -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "$DERIVED" \
    ${XCODE_PKG_ARGS[@]+"${XCODE_PKG_ARGS[@]}"} \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="-" \
    build-for-testing
fi

if [ ! -x "$APP_BUNDLE/Contents/MacOS/Reader" ]; then
  echo "error: built Reader.app missing at $APP_BUNDLE" >&2
  exit 1
fi

ORIG_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || echo 'com.reader.Reader')"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $READER_ISO_BUNDLE_ID" "$APP_BUNDLE/Contents/Info.plist"

# Re-sign Debug host app explicitly with hardened runtime + Debug test entitlements so
# ad-hoc signing never strips hardened runtime and XCTest injection succeeds cleanly.
codesign --force --options runtime \
  --entitlements "$ROOT/App/Reader/ReaderDebug.entitlements" \
  --sign "-" \
  "$APP_BUNDLE"

PARALLEL_ARGS=()
HAS_PARALLEL_FLAG=0
HAS_ONLY_TESTING=0
for arg in "$@"; do
  case "$arg" in
    -parallel-testing-enabled|-maximum-concurrent-test-simulator-destinations|-parallel-testing-worker-count) HAS_PARALLEL_FLAG=1 ;;
    -only-testing:*) HAS_ONLY_TESTING=1 ;;
  esac
done
if [ "$HAS_PARALLEL_FLAG" -eq 0 ] && [ "$HAS_ONLY_TESTING" -eq 0 ] && [ "${READER_APPTEST_WORKERS:-4}" -gt 1 ]; then
  PARALLEL_ARGS=(-parallel-testing-enabled YES -parallel-testing-worker-count "${READER_APPTEST_WORKERS:-4}")
fi

echo "==> [apptest] running ReaderAppTests (artifacts: $ARTIFACT_DIR, workers: ${READER_APPTEST_WORKERS:-4})"
xcodebuild \
  -project "$ROOT/Reader.xcodeproj" \
  -scheme ReaderTests \
  -configuration Debug \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$DERIVED" \
  ${XCODE_PKG_ARGS[@]+"${XCODE_PKG_ARGS[@]}"} \
  ${PARALLEL_ARGS[@]+"${PARALLEL_ARGS[@]}"} \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="-" \
  test-without-building \
  "$@"
