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
SYNC_SERVER_PID=""
SYNC_SERVER_PORT=""
SYNC_SERVER_SCRATCH=""
SYNC_SERVER_ERR=""

cleanup() {
  local rc=$?
  exec 4>&- 2>/dev/null || true
  if [[ -n "$SYNC_SERVER_PID" ]] && kill -0 "$SYNC_SERVER_PID" 2>/dev/null; then
    kill "$SYNC_SERVER_PID" 2>/dev/null || true
    wait "$SYNC_SERVER_PID" 2>/dev/null || true
  fi
  if [[ -n "$SYNC_SERVER_SCRATCH" && -d "$SYNC_SERVER_SCRATCH" ]]; then
    if [[ "$rc" -eq 0 ]]; then
      rm -rf "$SYNC_SERVER_SCRATCH"
    fi
  fi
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

FLOW_BIN=""
if [[ -n "${READER_SWIFTPM_CACHE:-}" && -x "$READER_SWIFTPM_CACHE/ReaderE2E/debug/reader-flow" ]]; then
  if [[ -z "$(find "$ROOT/Packages/ReaderE2E/Sources" "$ROOT/Packages/ReaderE2E/Package.swift" "$ROOT/Packages/ReaderCore/Sources" "$ROOT/Packages/ReaderTestSupport/Sources" -maxdepth 4 \( -name '*.swift' -o -name 'Package.swift' -o -name 'Package.resolved' \) -newer "$READER_SWIFTPM_CACHE/ReaderE2E/debug/reader-flow" -print -quit 2>/dev/null || true)" ]]; then
    FLOW_BIN="$READER_SWIFTPM_CACHE/ReaderE2E/debug/reader-flow"
    echo "==> [e2e] reused up-to-date reader-flow"
  fi
fi
if [[ -z "$FLOW_BIN" ]]; then
  echo "==> [e2e] building reader-flow"
  swift build --package-path "$ROOT/Packages/ReaderE2E" \
    ${SWIFT_SCRATCH_ARGS[@]+"${SWIFT_SCRATCH_ARGS[@]}"} \
    --product reader-flow
  if [[ -n "${READER_SWIFTPM_CACHE:-}" && -x "$READER_SWIFTPM_CACHE/ReaderE2E/debug/reader-flow" ]]; then
    FLOW_BIN="$READER_SWIFTPM_CACHE/ReaderE2E/debug/reader-flow"
  else
    FLOW_BIN_DIR="$(swift build --package-path "$ROOT/Packages/ReaderE2E" \
      ${SWIFT_SCRATCH_ARGS[@]+"${SWIFT_SCRATCH_ARGS[@]}"} \
      --show-bin-path)"
    FLOW_BIN="$FLOW_BIN_DIR/reader-flow"
  fi
fi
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

# Start a verified loopback fake-sync-server.ts (FAKE_VALIDATE=1) whenever a sync E2E flow
# is in scope and the caller did not already provide READER_TEST_SYNC_URL.
NEED_SYNC_SERVER=0
if [[ -z "${READER_TEST_SYNC_URL:-}" ]]; then
  if [[ -f "$FLOW_TARGET" ]]; then
    if grep -q "READER_TEST_SYNC_URL" "$FLOW_TARGET" 2>/dev/null; then
      NEED_SYNC_SERVER=1
    fi
  elif [[ -d "$FLOW_TARGET" ]]; then
    INCLUDE_TAGS_ARG=""
    EXCLUDE_TAGS_ARG=""
    NEXT_FLAG=""
    for a in "${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}"; do
      if [[ "$NEXT_FLAG" == "include" ]]; then
        INCLUDE_TAGS_ARG="${INCLUDE_TAGS_ARG:+$INCLUDE_TAGS_ARG,}$a"
        NEXT_FLAG=""
      elif [[ "$NEXT_FLAG" == "exclude" ]]; then
        EXCLUDE_TAGS_ARG="${EXCLUDE_TAGS_ARG:+$EXCLUDE_TAGS_ARG,}$a"
        NEXT_FLAG=""
      elif [[ "$a" == "--include-tags" ]]; then
        NEXT_FLAG="include"
      elif [[ "$a" == "--exclude-tags" ]]; then
        NEXT_FLAG="exclude"
      fi
    done
    case ",$EXCLUDE_TAGS_ARG," in
      *,sync,*) NEED_SYNC_SERVER=0 ;;
      *)
        if [[ -z "$INCLUDE_TAGS_ARG" ]]; then
          NEED_SYNC_SERVER=1
        else
          case ",$INCLUDE_TAGS_ARG," in
            *,full,*|*,sync,*) NEED_SYNC_SERVER=1 ;;
          esac
        fi
        ;;
    esac
  fi
fi

if [[ "$NEED_SYNC_SERVER" -eq 1 ]]; then
  MOBILE_DIR="$ROOT/apps/mobile"
  TSX_BIN="$MOBILE_DIR/node_modules/.bin/tsx"
  if [[ ! -x "$TSX_BIN" ]]; then
    echo "error: sync E2E flow requires $TSX_BIN (run: npm ci --prefix apps/mobile)" >&2
    exit 1
  fi
  SYNC_SERVER_SCRATCH="$(mktemp -d "$TMP_ROOT/reader-e2e-sync.XXXXXX")"
  SYNC_PORT_FIFO="$SYNC_SERVER_SCRATCH/server-stdout.fifo"
  SYNC_SERVER_ERR="$SYNC_SERVER_SCRATCH/server-stderr.log"
  mkfifo "$SYNC_PORT_FIFO"
  exec 4<>"$SYNC_PORT_FIFO"

  echo "==> [e2e] starting loopback fake-sync-server.ts (FAKE_VALIDATE=1)"
  FAKE_VALIDATE=1 "$TSX_BIN" "$MOBILE_DIR/scripts/fake-sync-server.ts" >&4 2>"$SYNC_SERVER_ERR" &
  SYNC_SERVER_PID=$!

  FIRST_LINE=""
  if ! FIRST_LINE="$(python3 -c '
import errno, os, select, sys, time
pid, deadline = int(sys.argv[1]), time.monotonic() + float(sys.argv[2])
buf = b""
while time.monotonic() < deadline:
    remaining = max(0.0, min(0.1, deadline - time.monotonic()))
    ready, _, _ = select.select([0], [], [], remaining)
    if ready:
        chunk = os.read(0, 4096)
        if not chunk:
            sys.exit(1)
        buf += chunk
        if b"\n" in buf:
            print(buf.split(b"\n", 1)[0].decode("utf-8").strip())
            sys.exit(0)
    else:
        try:
            os.kill(pid, 0)
        except OSError as exc:
            if exc.errno == errno.ESRCH:
                sys.exit(1)
sys.exit(1)
' "$SYNC_SERVER_PID" 15 <&4)"; then
    echo "error: fake-sync-server.ts did not emit {\"port\": N} within 15s" >&2
    cat "$SYNC_SERVER_ERR" >&2 || true
    exit 1
  fi

  SYNC_SERVER_PORT="$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])["port"])' "$FIRST_LINE")"
  if [[ -z "$SYNC_SERVER_PORT" ]] || ! [[ "$SYNC_SERVER_PORT" -gt 0 ]] 2>/dev/null; then
    echo "error: invalid port line from fake-sync-server.ts: $FIRST_LINE" >&2
    cat "$SYNC_SERVER_ERR" >&2 || true
    exit 1
  fi
  if ! curl -sf "http://127.0.0.1:${SYNC_SERVER_PORT}/_admin/state" >/dev/null; then
    echo "error: fake-sync-server.ts failed readiness check on 127.0.0.1:${SYNC_SERVER_PORT}" >&2
    cat "$SYNC_SERVER_ERR" >&2 || true
    exit 1
  fi
  export READER_TEST_SYNC_URL="http://127.0.0.1:${SYNC_SERVER_PORT}/v1/reader"
  echo "==> [e2e] fake sync server ready at $READER_TEST_SYNC_URL (pid=$SYNC_SERVER_PID)"
fi

echo "==> [e2e] running reader-flow test $FLOW_TARGET ${EXTRA_ARGS[*]:-}"
FLOW_EXIT=0
"$FLOW_BIN" test "$FLOW_TARGET" \
  ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"} \
  --app "$APP" \
  --manifest "$ROOT/testdata/corpus/manifest.json" \
  --leaks-allowlist "$ROOT/Tests/E2E/leaks-allowlist.txt" \
  --log-dir "$LOG_DIR" \
  --format junit \
  --output "$E2E_LOG_DIR/junit.xml" || FLOW_EXIT=$?

if [[ -n "$SYNC_SERVER_PID" ]]; then
  echo "==> [e2e] shutting down fake sync server and verifying FAKE_VALIDATE"
  curl -sf -X POST "http://127.0.0.1:${SYNC_SERVER_PORT}/_admin/shutdown" >/dev/null || true
  SERVER_EXIT=0
  wait "$SYNC_SERVER_PID" || SERVER_EXIT=$?
  SYNC_SERVER_PID=""
  if [[ "$SERVER_EXIT" -ne 0 ]]; then
    echo "error: fake-sync-server.ts exited with status $SERVER_EXIT" >&2
    cat "$SYNC_SERVER_ERR" >&2 || true
    exit 1
  fi
  if [[ -s "$SYNC_SERVER_ERR" ]]; then
    echo "error: fake-sync-server.ts logged errors to stderr:" >&2
    cat "$SYNC_SERVER_ERR" >&2
    exit 1
  fi
fi

exit "$FLOW_EXIT"
