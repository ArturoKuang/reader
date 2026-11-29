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
  DERIVED="$ROOT/build/apptest"
fi
XCODE_PKG_ARGS=()
if [ -n "${READER_SOURCE_PACKAGES_DIR:-}" ]; then
  XCODE_PKG_ARGS=(-clonedSourcePackagesDirPath "$READER_SOURCE_PACKAGES_DIR")
fi
APP_BUNDLE="$DERIVED/Build/Products/Debug/Reader.app"
cleanup() {
  local rc=$?
  if [ -d "$APP_BUNDLE" ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
      -u "$APP_BUNDLE" >/dev/null 2>&1 || true
  fi
  reader_iso_finish "$rc" || rc=$?
  exit "$rc"
}
trap cleanup EXIT

TMP_ROOT="${TMPDIR:-/tmp}"; TMP_ROOT="${TMP_ROOT%/}"
CHECK_LOG_DIR="${READER_CHECK_LOG_DIR:-$TMP_ROOT/reader-check}"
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

echo "==> [apptest] generating Reader.xcodeproj"
xcodegen generate --spec "$ROOT/project.yml" --project "$ROOT" --quiet

echo "==> [apptest] building ReaderTests (bundle id: $READER_ISO_BUNDLE_ID)"
xcodebuild \
  -project "$ROOT/Reader.xcodeproj" \
  -scheme ReaderTests \
  -configuration Debug \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$DERIVED" \
  ${XCODE_PKG_ARGS[@]+"${XCODE_PKG_ARGS[@]}"} \
  "PRODUCT_BUNDLE_IDENTIFIER=$READER_ISO_BUNDLE_ID" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="-" \
  OTHER_CODE_SIGN_FLAGS="--options=runtime" \
  build-for-testing

if [ ! -x "$APP_BUNDLE/Contents/MacOS/Reader" ]; then
  echo "error: built Reader.app missing at $APP_BUNDLE" >&2
  exit 1
fi

# Re-sign Debug host app explicitly with hardened runtime + Debug test entitlements so
# ad-hoc signing never strips hardened runtime and XCTest injection succeeds cleanly.
codesign --force --options runtime \
  --entitlements "$ROOT/App/Reader/ReaderDebug.entitlements" \
  --sign "-" \
  "$APP_BUNDLE"

echo "==> [apptest] running ReaderAppTests (artifacts: $ARTIFACT_DIR)"
xcodebuild \
  -project "$ROOT/Reader.xcodeproj" \
  -scheme ReaderTests \
  -configuration Debug \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$DERIVED" \
  ${XCODE_PKG_ARGS[@]+"${XCODE_PKG_ARGS[@]}"} \
  "PRODUCT_BUNDLE_IDENTIFIER=$READER_ISO_BUNDLE_ID" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="-" \
  test-without-building \
  "$@"
