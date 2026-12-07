#!/usr/bin/env bash
# Installs Reader's repository-managed git hooks (.githooks/pre-commit and .githooks/pre-push).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

chmod +x .githooks/pre-commit .githooks/pre-push Scripts/lint.sh Scripts/check.sh Scripts/smoke-test.sh

git config core.hooksPath .githooks
echo "Installed git hooks: core.hooksPath=$(git config --get core.hooksPath)"

for tool in swift npm shellcheck swiftlint gitleaks; do
  if command -v "$tool" >/dev/null 2>&1; then
    printf '  [OK]      %s -> %s\n' "$tool" "$(command -v "$tool")"
  else
    printf '  [MISSING] %s\n' "$tool"
  fi
done
