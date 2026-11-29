#!/bin/bash
# Pre-build smoke test for Reader.
# Runs unit tests, a raw macOS 15 arm64 Debug xcodebuild, and an isolated launch of the built
# app against a throwaway PDF. Isolation comes from Scripts/lib/isolate.sh: the launch never
# shares the user's Reader data, preferences, or saved state, and the PDF's bytes must not change.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=Scripts/lib/isolate.sh
. "$ROOT/Scripts/lib/isolate.sh"

for tool in xcodegen xcodebuild swift python3; do
  if ! command -v "$tool" >/dev/null; then
    echo "error: $tool is required" >&2
    exit 1
  fi
done

reader_iso_init smoke
trap 'reader_iso_finish $?' EXIT
DERIVED="${READER_SMOKE_DERIVED:-$ROOT/build/smoke}"

echo "==> 1. swift test (Packages/ReaderCore)"
swift test --package-path "$ROOT/Packages/ReaderCore"

if [[ -d "$ROOT/Packages/ReaderSync" ]]; then
  echo "==> 1b. swift test (Packages/ReaderSync)"
  swift test --package-path "$ROOT/Packages/ReaderSync"
fi

echo "==> 2. generate project + raw xcodebuild (macOS 15, Debug, arm64)"
xcodegen generate --spec "$ROOT/project.yml"

# Capture the real xcodebuild exit code. Never pipe through tail/tee.
set +e
# shellcheck disable=SC2046
xcodebuild \
  -project "$ROOT/Reader.xcodeproj" \
  -scheme Reader \
  -configuration Debug \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$DERIVED" \
  MACOSX_DEPLOYMENT_TARGET=15.0 \
  CODE_SIGNING_REQUIRED=NO \
  $(reader_iso_build_args) \
  build
XCODE_STATUS=$?
set -e
if [[ $XCODE_STATUS -ne 0 ]]; then
  echo "error: xcodebuild exited $XCODE_STATUS" >&2
  exit "$XCODE_STATUS"
fi
echo "xcodebuild exited 0"

APP="$DERIVED/Build/Products/Debug/Reader.app"
if [[ ! -x "$APP/Contents/MacOS/Reader" ]]; then
  echo "error: built app missing at $APP" >&2
  exit 1
fi

echo "==> 3. isolated launch of $READER_ISO_BUNDLE_ID"
PDF="$READER_ISO_BOOKS/Smoke.pdf"
# Minimal one-page PDF written only under the scratch tree.
python3 - "$PDF" << 'PY'
import sys
path = sys.argv[1]
objects = [
    b"1 0 obj<< /Type /Catalog /Pages 2 0 R >>endobj\n",
    b"2 0 obj<< /Type /Pages /Kids [3 0 R] /Count 1 >>endobj\n",
    b"3 0 obj<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>endobj\n",
]
parts = [b"%PDF-1.4\n"]
offsets = [0]
pos = len(parts[0])
for obj in objects:
    offsets.append(pos)
    parts.append(obj)
    pos += len(obj)
xref_start = pos
xref = [f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode()]
for off in offsets[1:]:
    xref.append(f"{off:010d} 00000 n \n".encode())
trailer = (
    f"trailer<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref_start}\n%%EOF\n"
).encode()
with open(path, "wb") as handle:
    handle.write(b"".join(parts + xref + [trailer]))
PY
reader_iso_track_book "$PDF"

reader_iso_launch "$APP" "$PDF"
APP_PID="$READER_ISO_PID"

# Stay alive cleanly for a few seconds (no crash) with the temp PDF open.
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
  if ! kill -0 "$APP_PID" 2>/dev/null; then
    echo "error: Reader exited early; log:" >&2
    cat "$READER_ISO_LOG" >&2 || true
    exit 1
  fi
  sleep 0.5
done

if grep -Eiq 'fatal error|EXC_|SIGABRT|SIGSEGV|Trace/BPT trap|does not exist|couldn.?t open|failed to open' "$READER_ISO_LOG"; then
  echo "error: isolated launch log reported a failure:" >&2
  cat "$READER_ISO_LOG" >&2
  exit 1
fi

if ! ps -p "$APP_PID" -o command= | grep -q "$PDF"; then
  echo "error: scratch Reader is no longer holding the temp PDF on its command line" >&2
  ps -p "$APP_PID" -o command= >&2 || true
  exit 1
fi

if command -v lsof >/dev/null; then
  if lsof -p "$APP_PID" 2>/dev/null | grep -q "$PDF"; then
    echo "temp PDF is open in the scratch process"
  else
    echo "note: lsof did not list the temp PDF yet; argv still has it"
  fi
fi

echo "isolated Reader (PID $APP_PID, $READER_ISO_BUNDLE_ID) launched and stayed alive"
# The EXIT trap stops only this PID, checks the PDF's hash, and removes the scratch tree.
echo "smoke-test: pass"
