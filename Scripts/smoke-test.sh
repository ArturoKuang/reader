#!/bin/bash
# Pre-build smoke test for Reader.
# Runs ReaderCore and ReaderSync unit tests, builds Debug Reader.app, and proves an isolated
# launch opens a corpus PDF, paints its first page, reports healthy state via the Debug E2E
# socket, quits cleanly, leaves book bytes unchanged (SHA-256), and cleans up scratch.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

for tool in xcodegen xcodebuild swift codesign python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: $tool is required" >&2
    exit 1
  fi
done

echo "==> 1. swift test (Packages/ReaderCore)"
swift test --package-path "$ROOT/Packages/ReaderCore"

if [[ -d "$ROOT/Packages/ReaderSync" ]]; then
  echo "==> 1b. swift test (Packages/ReaderSync)"
  swift test --package-path "$ROOT/Packages/ReaderSync"
fi

echo "==> 2. Debug build (Reader.app)"
DERIVED="${READER_BUILD_DIR:-$ROOT/build}"
APP="$DERIVED/Build/Products/Debug/Reader.app"
if [[ "${READER_SMOKE_SKIP_BUILD:-0}" == "1" && -x "$APP/Contents/MacOS/Reader" ]]; then
  echo "    reusing prebuilt $APP"
else
  "$ROOT/Scripts/ci/ensure-xcodeproj.sh"
  PKG_ARGS=()
  if [[ -n "${READER_SOURCE_PACKAGES_DIR:-}" ]]; then
    PKG_ARGS=(-clonedSourcePackagesDirPath "$READER_SOURCE_PACKAGES_DIR")
    if [[ -d "$READER_SOURCE_PACKAGES_DIR/checkouts" && -f "$ROOT/Reader.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" ]]; then
      PKG_ARGS+=(-onlyUsePackageVersionsFromResolvedFile)
    fi
  fi
  xcodebuild -project "$ROOT/Reader.xcodeproj" -scheme Reader -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" \
    ${PKG_ARGS[@]+"${PKG_ARGS[@]}"} \
    MACOSX_DEPLOYMENT_TARGET=15.0 CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- \
    build >/dev/null
fi
if [[ ! -x "$APP/Contents/MacOS/Reader" ]]; then
  echo "error: built Reader.app not found at $APP" >&2
  exit 1
fi

echo "==> 3. Isolated launch smoke check (pdf-text-10p)"
# shellcheck source=lib/isolate.sh
source "$ROOT/Scripts/lib/isolate.sh"

BOOK_SRC="$ROOT/testdata/corpus/small/text-10p.pdf"
if [[ ! -f "$BOOK_SRC" ]]; then
  echo "error: corpus smoke book missing at $BOOK_SRC" >&2
  exit 1
fi

reader_iso_init smoke
SMOKE_STATUS=0
trap 'reader_iso_finish "$SMOKE_STATUS"' EXIT

reader_iso_copy_books "$BOOK_SRC"
STAGED_BOOK="$READER_ISO_BOOKS/$(basename "$BOOK_SRC")"
SOCK="$READER_ISO_SCRATCH/e2e.sock"
SIGNALS="$READER_ISO_SCRATCH/signals.jsonl"

# Re-stamp scratch copy with unique bundle ID so LaunchServices / defaults stay isolated.
cp -R "$APP" "$READER_ISO_SCRATCH/Reader.app"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $READER_ISO_BUNDLE_ID" \
  "$READER_ISO_SCRATCH/Reader.app/Contents/Info.plist" >/dev/null
codesign --force --deep --sign - "$READER_ISO_SCRATCH/Reader.app" >/dev/null 2>&1

READER_TEST_MODE=1 \
READER_E2E_SOCKET="$SOCK" \
READER_TEST_SIGNALS="$SIGNALS" \
  reader_iso_launch "$READER_ISO_SCRATCH/Reader.app"

if ! python3 - "$SOCK" "$STAGED_BOOK" <<'PY'; then
import json, os, socket, sys, time

sock_path, book_path = sys.argv[1], sys.argv[2]

def rpc(cmd, params=None, timeout=15.0):
    deadline = time.monotonic() + timeout
    last_err = None
    while time.monotonic() < deadline:
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
                s.settimeout(max(1.0, deadline - time.monotonic()))
                s.connect(sock_path)
                req = {"id": f"smoke-{time.time_ns()}", "command": cmd, "params": params or {}}
                s.sendall((json.dumps(req) + "\n").encode("utf-8"))
                buf = b""
                while b"\n" not in buf:
                    chunk = s.recv(65536)
                    if not chunk:
                        break
                    buf += chunk
                resp = json.loads(buf.decode("utf-8").splitlines()[0])
                if not resp.get("ok"):
                    raise RuntimeError(f"E2E command {cmd} failed: {resp.get('error')}")
                return resp.get("result") or {}
        except (FileNotFoundError, ConnectionRefusedError) as err:
            last_err = err
            time.sleep(0.1)
    raise RuntimeError(f"Timed out connecting to {sock_path}: {last_err}")

# Wait for E2E socket to come up.
state = rpc("state", timeout=20.0)
assert state.get("pid"), f"expected pid in state: {state}"

# Open corpus PDF and wait for reader.page.firstDrawn.
opened = rpc("openBook", {"path": book_path}, timeout=20.0)
assert opened.get("opened"), f"openBook failed: {opened}"

deadline = time.monotonic() + 20.0
drawn = False
while time.monotonic() < deadline:
    sigs = rpc("signals", {"since": 0}).get("signals", [])
    if any(s.get("name") == "reader.page.firstDrawn" for s in sigs):
        drawn = True
        break
    time.sleep(0.1)
assert drawn, "Timed out waiting for reader.page.firstDrawn"

state = rpc("state")
docs = state.get("documents", [])
assert len(docs) == 1, f"expected 1 open document, got {docs}"
assert docs[0].get("pageCount", 0) >= 1, f"expected pageCount >= 1, got {docs[0]}"
assert not docs[0].get("error"), f"unexpected document error: {docs[0]}"

rpc("quit")
print(f"smoke-isolated: opened {os.path.basename(book_path)} ({docs[0].get('pageCount')} pages), pid={state.get('pid')}")
PY
  SMOKE_STATUS=1
  exit 1
fi

echo "smoke-test: pass"
