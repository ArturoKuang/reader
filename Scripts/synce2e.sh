#!/bin/bash
# synce2e.sh: end-to-end sync verification against the local HTTP fake server.
#
# Runs:
#   1. Starts apps/mobile/scripts/fake-sync-server.ts on 127.0.0.1:0 with FAKE_VALIDATE=1.
#   2. Typechecks apps/mobile (catches wire.ts field drift immediately).
#   3. Runs Swift FakeServerIntegrationTests against the running fake server.
#   4. Runs the real two-client scenario (Swift ReaderSyncDriver + Phone TS SyncEngine)
#      through all 7 steps of spec §7.6 against the same fake server.
#   5. Gracefully shuts down the fake server and fails if FAKE_VALIDATE saw any mismatch.
#
# Works with macOS bash 3.2. Zero fixed sleeps; waits on pipes/exit codes with timeouts.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MOBILE="$ROOT/apps/mobile"
TSX="$MOBILE/node_modules/.bin/tsx"
TMP_ROOT="${TMPDIR:-/tmp}"; TMP_ROOT="${TMP_ROOT%/}"
SCRATCH="$(mktemp -d "$TMP_ROOT/reader-synce2e.XXXXXX")"
SERVER_PID=""
PORT=""

cleanup() {
  local rc=$?
  exec 3>&- 2>/dev/null || true
  if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  if [ "$rc" -eq 0 ]; then
    rm -rf "$SCRATCH"
  else
    echo "synce2e failed; scratch kept at $SCRATCH" >&2
  fi
  exit "$rc"
}
trap cleanup EXIT

if [ ! -x "$TSX" ]; then
  echo "error: tsx not found at $TSX (run: npm ci --prefix apps/mobile)" >&2
  exit 1
fi

if [ "${READER_SYNCE2E_SKIP_TYPECHECK:-0}" != "1" ]; then
  echo "==> [synce2e] typechecking mobile wire & sync types"
  npm --prefix "$MOBILE" run typecheck
fi

echo "==> [synce2e] generating JSON schemas and starting fake-sync-server.ts (FAKE_VALIDATE=1)"
SCHEMAS_DIR="$SCRATCH/schemas"
python3 -I "$ROOT/docs/sync-design/tools/make_schemas.py" "$SCHEMAS_DIR" >/dev/null
PORT_FIFO="$SCRATCH/server-stdout.fifo"
SERVER_ERR="$SCRATCH/server-stderr.log"
mkfifo "$PORT_FIFO"
exec 3<>"$PORT_FIFO"

FAKE_VALIDATE=1 FAKE_SCHEMAS_DIR="$SCHEMAS_DIR" "$TSX" "$MOBILE/scripts/fake-sync-server.ts" >&3 2>"$SERVER_ERR" &
SERVER_PID=$!

# Read the first stdout line `{"port": N}` and extract port in one Python call (no fixed sleep).
PORT=""
if ! PORT="$(python3 -c '
import errno, json, os, select, sys, time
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
            line = buf.split(b"\n", 1)[0].decode("utf-8").strip()
            print(json.loads(line)["port"])
            sys.exit(0)
    else:
        try:
            os.kill(pid, 0)
        except OSError as exc:
            if exc.errno == errno.ESRCH:
                sys.exit(1)
sys.exit(1)
' "$SERVER_PID" 15 <&3)"; then
  echo "error: fake-sync-server.ts did not emit valid {\"port\": N} within 15s" >&2
  cat "$SERVER_ERR" >&2 || true
  exit 1
fi
if [ -z "$PORT" ] || [ "$PORT" -le 0 ] 2>/dev/null; then
  echo "error: invalid port from fake-sync-server.ts: $PORT" >&2
  cat "$SERVER_ERR" >&2 || true
  exit 1
fi
FAKE_URL="http://127.0.0.1:${PORT}/v1/reader"
echo "==> [synce2e] fake server listening at $FAKE_URL (pid=$SERVER_PID)"

SWIFT_SCRATCH_ARGS=()
if [ -n "${READER_SWIFTPM_CACHE:-}" ]; then
  SWIFT_SCRATCH_ARGS=(--scratch-path "$READER_SWIFTPM_CACHE/ReaderSync-e2e")
fi

echo "==> [synce2e] running Swift FakeServerIntegrationTests"
READER_SYNC_FAKE_URL="$FAKE_URL" swift test --parallel --package-path "$ROOT/Packages/ReaderSync" ${SWIFT_SCRATCH_ARGS[@]+"${SWIFT_SCRATCH_ARGS[@]}"} --filter FakeServerIntegrationTests

DRIVER_BIN=""
if [ -n "${READER_SWIFTPM_CACHE:-}" ]; then
  DRIVER_BIN="$READER_SWIFTPM_CACHE/ReaderSync-e2e/debug/ReaderSyncDriver"
else
  DRIVER_BIN="$ROOT/Packages/ReaderSync/.build/debug/ReaderSyncDriver"
fi
if [ ! -x "$DRIVER_BIN" ] || [ -n "$(find "$ROOT/Packages/ReaderSync/Package.swift" "$ROOT/Packages/ReaderSync/Sources" \
    "$ROOT/Packages/ReaderCore/Package.swift" "$ROOT/Packages/ReaderCore/Sources" \
    -type f -newer "$DRIVER_BIN" -print -quit 2>/dev/null)" ]; then
  echo "==> [synce2e] building Swift ReaderSyncDriver"
  swift build --package-path "$ROOT/Packages/ReaderSync" ${SWIFT_SCRATCH_ARGS[@]+"${SWIFT_SCRATCH_ARGS[@]}"} --product ReaderSyncDriver
  if [ ! -x "$DRIVER_BIN" ]; then
    BIN_PATH="$(swift build --package-path "$ROOT/Packages/ReaderSync" ${SWIFT_SCRATCH_ARGS[@]+"${SWIFT_SCRATCH_ARGS[@]}"} --show-bin-path)"
    DRIVER_BIN="$BIN_PATH/ReaderSyncDriver"
  fi
fi
if [ ! -x "$DRIVER_BIN" ]; then
  echo "error: ReaderSyncDriver binary not found at $DRIVER_BIN" >&2
  exit 1
fi

echo "==> [synce2e] running two-client scenario (Swift SyncEngine <-> Phone TS SyncEngine)"
"$TSX" "$MOBILE/scripts/synce2e-scenario.ts" \
  --url "$FAKE_URL" \
  --mac-driver "$DRIVER_BIN" \
  --scratch "$SCRATCH"

echo "==> [synce2e] shutting down fake server and checking FAKE_VALIDATE exit code"
curl -sf -X POST "http://127.0.0.1:${PORT}/_admin/shutdown" >/dev/null
SERVER_EXIT=0
wait "$SERVER_PID" || SERVER_EXIT=$?
SERVER_PID=""
if [ "$SERVER_EXIT" -ne 0 ]; then
  echo "error: fake-sync-server.ts exited with status $SERVER_EXIT" >&2
  cat "$SERVER_ERR" >&2 || true
  exit 1
fi
if [ -s "$SERVER_ERR" ]; then
  echo "error: fake-sync-server.ts logged errors to stderr:" >&2
  cat "$SERVER_ERR" >&2
  exit 1
fi

echo "==> [synce2e] PASS"
