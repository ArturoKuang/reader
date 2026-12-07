#!/usr/bin/env bash
# check-release-driver.sh: Release proof that Debug-only E2E driver and test-mode
# doubles are completely absent from a Release Reader.app binary.
#
# Usage:
#   Scripts/check-release-driver.sh <path/to/Reader.app>
set -euo pipefail

if [ "$#" -ne 1 ] || [ -z "${1:-}" ]; then
  echo "Usage: $0 <path/to/Reader.app>" >&2
  exit 2
fi

APP_BUNDLE="$1"
MACOS_DIR="$APP_BUNDLE/Contents/MacOS"
MAIN_BINARY="$MACOS_DIR/Reader"

if [ ! -f "$MAIN_BINARY" ]; then
  echo "FAIL: Reader binary not found at $MAIN_BINARY" >&2
  exit 1
fi

FORBIDDEN_PATTERN='READER_E2E_SOCKET|E2ESocketServer|E2EDriverRouter|E2ETreeWalker|E2EInputActions|E2EWebAndSelection|E2EMetricsAndSnapshot|E2EIdleTracker|E2EDeepLinkAndVault|READER_TEST_MODE|READER_TEST_AI_SCRIPT|FakeAITransport|FakeCommandRunner|InMemorySecretBackend|SystemVoiceTTS|TestModeEnvironmentError|ProcessEnvironmentResolver'

BINARIES=()
while IFS= read -r candidate; do
  [ -n "$candidate" ] && BINARIES+=("$candidate")
done < <(find "$MACOS_DIR" -maxdepth 2 -type f 2>/dev/null | sort)

FAILURES=0

for bin in "${BINARIES[@]}"; do
  STRINGS_HITS="$(strings -a "$bin" 2>/dev/null | grep -E "$FORBIDDEN_PATTERN" | head -n 20 || true)"
  if [ -n "$STRINGS_HITS" ]; then
    echo "FAIL: Binary $bin contains forbidden E2E driver string(s):" >&2
    printf '%s\n' "$STRINGS_HITS" >&2
    FAILURES=$((FAILURES + 1))
  fi

  NM_HITS="$({ nm "$bin" 2>/dev/null || true; } | grep -E "$FORBIDDEN_PATTERN" | head -n 20 || true)"
  if [ -n "$NM_HITS" ]; then
    echo "FAIL: Binary $bin contains forbidden E2E driver symbol(s):" >&2
    printf '%s\n' "$NM_HITS" >&2
    FAILURES=$((FAILURES + 1))
  fi
done

if [ "$FAILURES" -gt 0 ]; then
  echo "Release E2E driver proof FAILED for $APP_BUNDLE" >&2
  exit 1
fi

echo "[PASS] Release proof: no E2E driver or test-mode symbols in $APP_BUNDLE (${#BINARIES[@]} binary checked)"
