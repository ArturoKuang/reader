#!/bin/bash
# Pre-build smoke test for Reader.
# Runs ReaderCore and ReaderSync unit tests, builds Debug Reader.app, and runs the
# isolated smoke.yaml E2E flow via reader-flow (verifying isolated launch, rendered
# reading surface, zero unallowed leaks, unchanged book SHA-256, and scratch cleanup).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

for tool in xcodegen xcodebuild swift codesign; do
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

echo "==> 2. Debug build + isolated smoke.yaml E2E flow via reader-flow"
"$ROOT/Scripts/e2e.sh" "$ROOT/Tests/E2E/flows/smoke.yaml"

echo "smoke-test: pass"
