#!/usr/bin/env bash
# G0 Static Analysis Gate for Reader.
# Runs Swift package builds, mobile TypeScript typecheck & eslint, shellcheck,
# actionlint, gitleaks secret scanning, conflict-marker checks, and code-quality ratchets.
# Usage:
#   ./Scripts/static-analysis.sh           # full repo check (CI / pre-push)
#   ./Scripts/static-analysis.sh --staged  # fast staged-only check (pre-commit)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

STAGED_ONLY=0
if [[ "${1:-}" == "--staged" ]]; then
  STAGED_ONLY=1
fi

FAILURES=0
step_ok() { printf '  [PASS] %s\n' "$1"; }
step_warn() { printf '  [WARN] %s\n' "$1"; }
step_fail() { printf '  [FAIL] %s\n' "$1" >&2; FAILURES=$((FAILURES + 1)); }

echo "==> G0: Static analysis (mode=$([ "$STAGED_ONLY" -eq 1 ] && echo staged || echo full))"

STAGED_FILES=()
if [[ "$STAGED_ONLY" -eq 1 ]]; then
  while IFS= read -r file; do
    [[ -n "$file" ]] && STAGED_FILES+=("$file")
  done < <(git diff --cached --name-only --diff-filter=ACMR)
  if [[ ${#STAGED_FILES[@]} -eq 0 ]]; then
    echo "No staged files; skipping static analysis."
    exit 0
  fi
fi

has_staged_match() {
  local pattern="$1"
  local f
  for f in "${STAGED_FILES[@]}"; do
    if [[ "$f" =~ $pattern ]]; then
      return 0
    fi
  done
  return 1
}

# Parallelize independent read-only linters in full repo mode (staged mode is already sub-second).
PARALLEL_DIR=""
if [[ "$STAGED_ONLY" -eq 0 ]]; then
  PARALLEL_DIR="$(mktemp -d "${TMPDIR:-/tmp}/reader-static.XXXXXX")"
  trap 'rm -rf "${PARALLEL_DIR:-}"' EXIT
fi

run_gitleaks() {
  if command -v gitleaks >/dev/null 2>&1; then
    if [[ "$STAGED_ONLY" -eq 1 ]]; then
      if gitleaks protect --staged --no-banner --redact >/dev/null 2>&1; then
        step_ok "gitleaks (staged secrets scan)"
      else
        gitleaks protect --staged --no-banner --redact >&2 || true
        step_fail "gitleaks detected a potential secret in staged changes"
      fi
    else
      if gitleaks detect --no-git --source "$ROOT" --no-banner --redact >/dev/null 2>&1; then
        step_ok "gitleaks (working tree secrets scan)"
      else
        gitleaks detect --no-git --source "$ROOT" --no-banner --redact >&2 || true
        step_fail "gitleaks detected a potential secret in repository"
      fi
    fi
  else
    if [[ "${CI:-}" == "true" ]]; then
      step_fail "gitleaks is required in CI but not found on PATH"
    else
      step_warn "gitleaks not installed locally; skipping secret scan (install: brew install gitleaks)"
    fi
  fi
}

run_shell_checks() {
  local targets=()
  if [[ "$STAGED_ONLY" -eq 1 ]]; then
    for f in "${STAGED_FILES[@]}"; do
      if [[ "$f" == *.sh || "$f" == .githooks/* ]]; then
        [[ -f "$f" ]] && targets+=("$f")
      fi
    done
  else
    for f in Scripts/*.sh Scripts/ci/*.sh .githooks/*; do
      [[ -f "$f" ]] && targets+=("$f")
    done
  fi

  if [[ ${#targets[@]} -gt 0 ]]; then
    local syntax_ok=1
    for f in "${targets[@]}"; do
      if ! bash -n "$f"; then
        syntax_ok=0
      fi
    done
    if [[ "$syntax_ok" -eq 1 ]]; then
      step_ok "bash -n syntax check (${#targets[@]} scripts)"
    else
      step_fail "bash -n syntax errors found"
    fi

    if command -v shellcheck >/dev/null 2>&1; then
      if shellcheck -S warning "${targets[@]}"; then
        step_ok "shellcheck -S warning (${#targets[@]} scripts)"
      else
        step_fail "shellcheck reported warnings/errors"
      fi
    elif [[ "${CI:-}" == "true" ]]; then
      step_fail "shellcheck is required in CI but not found on PATH"
    else
      step_warn "shellcheck not installed locally; skipping (install: brew install shellcheck)"
    fi
  fi
}

run_actionlint() {
  local want=0
  if [[ "$STAGED_ONLY" -eq 0 ]] || has_staged_match '^\.github/'; then
    want=1
  fi
  if [[ "$want" -eq 1 ]] && compgen -G ".github/workflows/*.yml" >/dev/null; then
    if command -v actionlint >/dev/null 2>&1; then
      if actionlint .github/workflows/*.yml; then
        step_ok "actionlint (.github/workflows/*.yml)"
      else
        step_fail "actionlint reported workflow errors"
      fi
    elif [[ "${CI:-}" == "true" ]]; then
      step_fail "actionlint is required in CI but not found on PATH"
    else
      step_warn "actionlint not installed locally; skipping (install: brew install actionlint)"
    fi
  fi
}

run_swiftlint() {
  if command -v swiftlint >/dev/null 2>&1; then
    if [[ "$STAGED_ONLY" -eq 1 ]]; then
      local files=()
      for f in "${STAGED_FILES[@]}"; do
        if [[ "$f" == Packages/ReaderCore/Sources/*.swift || "$f" == Packages/ReaderCore/Sources/*/*.swift || "$f" == Packages/ReaderSync/Sources/*.swift || "$f" == Packages/ReaderSync/Sources/*/*.swift || "$f" == App/Reader/*.swift || "$f" == App/Reader/*/*.swift ]]; then
          [[ -f "$f" ]] && files+=("$f")
        fi
      done
      if [[ ${#files[@]} -gt 0 ]]; then
        if swiftlint lint --config "$ROOT/.swiftlint.yml" --strict --quiet "${files[@]}"; then
          step_ok "swiftlint (${#files[@]} staged Swift files)"
        else
          step_fail "swiftlint reported violations in staged Swift files"
        fi
      fi
    else
      if swiftlint lint --config "$ROOT/.swiftlint.yml" --strict --quiet; then
        step_ok "swiftlint (.swiftlint.yml strict)"
      else
        step_fail "swiftlint reported violations"
      fi
    fi
  elif [[ "${CI:-}" == "true" ]]; then
    step_fail "swiftlint is required in CI but not found on PATH"
  else
    step_warn "swiftlint not installed locally; skipping Swift lint (install: brew install swiftlint)"
  fi
}

run_code_quality() {
  if [[ -x "$ROOT/Scripts/code-quality.sh" ]]; then
    if "$ROOT/Scripts/code-quality.sh"; then
      step_ok "code-quality architectural fitness & ratchet"
    else
      step_fail "code-quality architectural fitness & ratchet failed"
    fi
  fi
}

# 1. Merge conflict markers
if [[ "$STAGED_ONLY" -eq 1 ]]; then
  if git diff --cached --check >/dev/null 2>&1; then
    step_ok "git diff --cached --check (whitespace & conflict markers)"
  else
    git diff --cached --check >&2 || true
    step_fail "git diff --cached --check reported conflict markers or bad whitespace"
  fi
  run_gitleaks
  run_shell_checks
  run_actionlint
else
  # Launch independent read-only linters concurrently in full mode.
  (
    if git grep -nE '^(<<<<<<< |=======$|>>>>>>> )' -- ':!*package-lock.json' >/dev/null 2>&1; then
      git grep -nE '^(<<<<<<< |=======$|>>>>>>> )' -- ':!*package-lock.json' >&2 || true
      step_fail "merge conflict markers found in repository"
      exit 1
    else
      step_ok "no merge conflict markers"
    fi
  ) >"$PARALLEL_DIR/conflict.out" 2>"$PARALLEL_DIR/conflict.err" & p_conflict=$!
  ( FAILURES=0; run_gitleaks; exit "$FAILURES" ) >"$PARALLEL_DIR/gitleaks.out" 2>"$PARALLEL_DIR/gitleaks.err" & p_gitleaks=$!
  ( FAILURES=0; run_shell_checks; exit "$FAILURES" ) >"$PARALLEL_DIR/shell.out" 2>"$PARALLEL_DIR/shell.err" & p_shell=$!
  ( FAILURES=0; run_actionlint; exit "$FAILURES" ) >"$PARALLEL_DIR/actionlint.out" 2>"$PARALLEL_DIR/actionlint.err" & p_actionlint=$!
  ( FAILURES=0; run_swiftlint; exit "$FAILURES" ) >"$PARALLEL_DIR/swiftlint.out" 2>"$PARALLEL_DIR/swiftlint.err" & p_swiftlint=$!
  ( FAILURES=0; run_code_quality; exit "$FAILURES" ) >"$PARALLEL_DIR/quality.out" 2>"$PARALLEL_DIR/quality.err" & p_quality=$!
fi

# 5. Swift static build check on ReaderCore & ReaderSync
RUN_SWIFT=0
if [[ "$STAGED_ONLY" -eq 0 ]] || has_staged_match '\.swift$|Package\.swift$'; then
  RUN_SWIFT=1
fi
if [[ "$RUN_SWIFT" -eq 1 ]]; then
  if [[ "${READER_STATIC_SKIP_BUILDS:-0}" != "1" ]]; then
    CORE_BUILD_ARGS=()
    SYNC_BUILD_ARGS=()
    if [[ -n "${READER_SWIFTPM_CACHE:-}" ]]; then
      CORE_BUILD_ARGS=(--scratch-path "$READER_SWIFTPM_CACHE/ReaderCore")
      SYNC_BUILD_ARGS=(--scratch-path "$READER_SWIFTPM_CACHE/ReaderSync")
    fi
    if swift build --package-path "$ROOT/Packages/ReaderCore" ${CORE_BUILD_ARGS[@]+"${CORE_BUILD_ARGS[@]}"} --build-tests >/dev/null; then
      step_ok "swift build (Packages/ReaderCore + tests)"
    else
      step_fail "swift build failed for Packages/ReaderCore"
    fi
    if swift build --package-path "$ROOT/Packages/ReaderSync" ${SYNC_BUILD_ARGS[@]+"${SYNC_BUILD_ARGS[@]}"} --build-tests >/dev/null; then
      step_ok "swift build (Packages/ReaderSync + tests)"
    else
      step_fail "swift build failed for Packages/ReaderSync"
    fi
  fi
  if [[ "$STAGED_ONLY" -eq 1 ]]; then
    run_swiftlint
  fi
fi

# 6. Mobile TypeScript typecheck & eslint
RUN_MOBILE=0
if [[ "${READER_STATIC_SKIP_BUILDS:-0}" != "1" ]] && { [[ "$STAGED_ONLY" -eq 0 ]] || has_staged_match '^apps/mobile/'; }; then
  RUN_MOBILE=1
fi
if [[ "$RUN_MOBILE" -eq 1 && -f "apps/mobile/package.json" ]]; then
  if [[ -d "apps/mobile/node_modules" ]]; then
    if (cd apps/mobile && npm run typecheck); then
      step_ok "apps/mobile TypeScript typecheck (tsc --noEmit)"
    else
      step_fail "apps/mobile TypeScript typecheck failed"
    fi
    if (cd apps/mobile && npm run lint); then
      step_ok "apps/mobile eslint (expo lint)"
    else
      step_fail "apps/mobile eslint failed"
    fi
  elif [[ "${CI:-}" == "true" ]]; then
    step_fail "apps/mobile/node_modules missing in CI"
  else
    step_warn "apps/mobile/node_modules not present locally; skipping mobile tsc/eslint"
  fi
fi

# Collect parallel read-only linter results in deterministic order (full mode) or run code quality (staged mode).
if [[ "$STAGED_ONLY" -eq 1 ]]; then
  run_code_quality
else
  for item in "conflict:$p_conflict" "gitleaks:$p_gitleaks" "shell:$p_shell" "actionlint:$p_actionlint" "swiftlint:$p_swiftlint" "quality:$p_quality"; do
    key="${item%%:*}"
    pid="${item#*:}"
    if ! wait "$pid"; then
      FAILURES=$((FAILURES + 1))
    fi
    [[ -s "$PARALLEL_DIR/$key.out" ]] && cat "$PARALLEL_DIR/$key.out"
    [[ -s "$PARALLEL_DIR/$key.err" ]] && cat "$PARALLEL_DIR/$key.err" >&2
  done
fi

if [[ "$FAILURES" -gt 0 ]]; then
  echo "G0 static analysis FAILED with $FAILURES error(s)." >&2
  exit 1
fi
echo "G0 static analysis PASSED."
