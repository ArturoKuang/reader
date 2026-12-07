#!/usr/bin/env bash
# Lean static lint & boundary checks for Reader.
# Usage:
#   Scripts/lint.sh           # full repo check (CI / pre-push)
#   Scripts/lint.sh --staged  # fast staged-only check (pre-commit)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

STAGED_ONLY=0
[[ "${1:-}" == "--staged" ]] && STAGED_ONLY=1

FAIL=0
pass() { printf '  [PASS] %s\n' "$1"; }
warn() { printf '  [WARN] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

STAGED=()
if [[ "$STAGED_ONLY" -eq 1 ]]; then
  while IFS= read -r f; do [[ -n "$f" ]] && STAGED+=("$f"); done < <(git diff --cached --name-only --diff-filter=ACMR)
  [[ ${#STAGED[@]} -eq 0 ]] && { echo "No staged files; lint skipped."; exit 0; }
fi

# 1. Secret scan (gitleaks)
if command -v gitleaks >/dev/null 2>&1; then
  if [[ "$STAGED_ONLY" -eq 1 ]]; then
    gitleaks protect --staged --no-banner --redact >/dev/null 2>&1 && pass "gitleaks (staged)" || { gitleaks protect --staged --no-banner --redact >&2 || true; fail "gitleaks found potential secret"; }
  else
    gitleaks detect --no-git --source "$ROOT" --no-banner --redact >/dev/null 2>&1 && pass "gitleaks" || { gitleaks detect --no-git --source "$ROOT" --no-banner --redact >&2 || true; fail "gitleaks found potential secret"; }
  fi
elif [[ "${CI:-}" == "true" ]]; then
  fail "gitleaks required in CI"
else
  warn "gitleaks not installed"
fi

# 2. Shell syntax + shellcheck (including Scripts/lib/isolate.sh)
SHELL_FILES=()
if [[ "$STAGED_ONLY" -eq 1 ]]; then
  for f in "${STAGED[@]}"; do
    [[ ("$f" == *.sh || "$f" == .githooks/*) && -f "$f" ]] && SHELL_FILES+=("$f")
  done
else
  for f in Scripts/*.sh Scripts/ci/*.sh Scripts/lib/*.sh .githooks/*; do
    [[ -f "$f" ]] && SHELL_FILES+=("$f")
  done
fi
if [[ ${#SHELL_FILES[@]} -gt 0 ]]; then
  bash -n "${SHELL_FILES[@]}" && pass "bash -n (${#SHELL_FILES[@]} scripts)" || fail "bash -n failed"
  if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -S warning "${SHELL_FILES[@]}" && pass "shellcheck (${#SHELL_FILES[@]} scripts)" || fail "shellcheck failed"
  elif [[ "${CI:-}" == "true" ]]; then
    fail "shellcheck required in CI"
  else
    warn "shellcheck not installed"
  fi
fi

# 3. SwiftLint (strict)
if command -v swiftlint >/dev/null 2>&1; then
  if [[ "$STAGED_ONLY" -eq 1 ]]; then
    SWIFT_FILES=()
    for f in "${STAGED[@]}"; do
      [[ "$f" == *.swift && "$f" != *Tests/* && -f "$f" ]] && SWIFT_FILES+=("$f")
    done
    if [[ ${#SWIFT_FILES[@]} -gt 0 ]]; then
      swiftlint lint --config "$ROOT/.swiftlint.yml" --strict --quiet "${SWIFT_FILES[@]}" && pass "swiftlint (${#SWIFT_FILES[@]} staged)" || fail "swiftlint failed"
    fi
  else
    swiftlint lint --config "$ROOT/.swiftlint.yml" --strict --quiet && pass "swiftlint" || fail "swiftlint failed"
  fi
elif [[ "${CI:-}" == "true" ]]; then
  fail "swiftlint required in CI"
else
  warn "swiftlint not installed"
fi

# 4. Architecture invariants:
#    - ReaderCore imports only Foundation/CZLIB/CryptoKit/Darwin/Glibc/internal Reader* targets.
#    - ReaderSync stays headless (no AppKit/SwiftUI/PDFKit/WebKit) and never writes "Also changed outside Reader".
CORE_BAD="$(grep -rnE '^\s*(@_exported\s+)?import\s+' Packages/ReaderCore/Sources/ | grep -vE 'import\s+(Foundation|FoundationNetworking|CZLIB|CryptoKit|Darwin|Glibc|Reader[A-Za-z0-9_]*)\b' || true)"
if [[ -n "$CORE_BAD" ]]; then
  printf '%s\n' "$CORE_BAD" >&2
  fail "ReaderCore has forbidden non-Foundation import"
else
  pass "ReaderCore Foundation-only imports"
fi

SYNC_BAD="$(grep -rnE '^\s*import\s+(AppKit|SwiftUI|PDFKit|WebKit|UIKit)\b' Packages/ReaderSync/Sources/ || true)"
if [[ -n "$SYNC_BAD" ]]; then
  printf '%s\n' "$SYNC_BAD" >&2
  fail "ReaderSync must remain headless (no UI framework imports)"
else
  pass "ReaderSync headless imports"
fi

if grep -rn 'Also changed outside Reader' Packages/ReaderSync/Sources/ >/dev/null 2>&1; then
  fail "ReaderSync contains forbidden legacy string 'Also changed outside Reader'"
else
  pass "ReaderSync conflict-copy guard"
fi

# 4b. Hook installer script references only existing Scripts/*.sh paths
HOOK_REFS="$(grep -oE 'Scripts/[A-Za-z0-9_./-]+\.sh' Scripts/install-hooks.sh | sort -u || true)"
MISSING_HOOK_REF=""
for ref in $HOOK_REFS; do
  [[ -f "$ref" ]] || MISSING_HOOK_REF="${MISSING_HOOK_REF}${ref}"$'\n'
done
if [[ -n "$MISSING_HOOK_REF" ]]; then
  printf '%s' "$MISSING_HOOK_REF" >&2
  fail "Scripts/install-hooks.sh references missing script(s)"
else
  pass "install-hooks.sh script references"
fi

# 5. Mobile ESLint (full mode or when mobile files staged)
RUN_MOBILE=0
if [[ "$STAGED_ONLY" -eq 0 ]]; then
  RUN_MOBILE=1
else
  for f in "${STAGED[@]}"; do [[ "$f" == apps/mobile/* ]] && RUN_MOBILE=1 && break; done
fi
if [[ "$RUN_MOBILE" -eq 1 && -d "$ROOT/apps/mobile/node_modules" ]]; then
  npm --prefix "$ROOT/apps/mobile" run lint --silent && pass "mobile eslint" || fail "mobile eslint failed"
fi

[[ "$FAIL" -eq 0 ]]
