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

# 4c. Codegen freshness (tokens + sync contract)
if python3 "$ROOT/Scripts/gen-tokens.py" --check >/dev/null 2>&1; then
  pass "token codegen (spec/tokens.json)"
else
  python3 "$ROOT/Scripts/gen-tokens.py" --check >&2 || true
  fail "generated token files are stale (run: python3 Scripts/gen-tokens.py)"
fi

if python3 "$ROOT/Scripts/gen-contract.py" --check >/dev/null 2>&1; then
  pass "contract codegen (make_schemas.py)"
else
  python3 "$ROOT/Scripts/gen-contract.py" --check >&2 || true
  fail "generated contract files are stale (run: python3 Scripts/gen-contract.py)"
fi

# 4d. Typed AccessibilityID guard (no raw string literals under App/Reader/)
RAW_A11Y="$(grep -rnE '(setAccessibilityIdentifier|\.accessibilityIdentifier)\("' App/Reader/ --exclude='AccessibilityIDs.swift' --exclude-dir='E2E' || true)"
if [[ -n "$RAW_A11Y" ]]; then
  printf '%s\n' "$RAW_A11Y" >&2
  fail "raw string accessibilityIdentifier found in App/Reader/ (add a case to App/Reader/AccessibilityIDs.swift)"
else
  pass "typed AccessibilityID usage"
fi

# 4e. Ban fixed sleeps in hosted app tests (wait on ReaderSignals or AppTestHarness.waitUntil)
TEST_SLEEPS="$(python3 - "$ROOT/App/ReaderAppTests" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
pat = re.compile(r"\b(?:Thread\.sleep|usleep|sleep|Task\.sleep)\s*\(")
hits = []
for sf in sorted(root.rglob("*.swift")):
    for lineno, line in enumerate(sf.read_text(encoding="utf-8").splitlines(), 1):
        code = line.split("//", 1)[0]
        if pat.search(code):
            hits.append(f"{sf.relative_to(root.parent.parent)}:{lineno}: {line.strip()}")
print("\n".join(hits))
PY
)"
if [[ -n "$TEST_SLEEPS" ]]; then
  printf '%s\n' "$TEST_SLEEPS" >&2
  fail "fixed sleep found in App/ReaderAppTests/ (use ReaderSignals or AppTestHarness.waitUntil)"
else
  pass "no fixed sleeps in App/ReaderAppTests"
fi

# 4f. Android asset stem uniqueness + agent config/skill mirrors + AGENTS.md/GEMINI.md path freshness
if python3 - "$ROOT" <<'PY'; then
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
errors = []

# Android flattens extensions when generating resource names; duplicate stems break release builds.
assets_root = root / "apps" / "mobile" / "assets"
if assets_root.is_dir():
    by_stem: dict[str, list[str]] = {}
    for p in sorted(assets_root.rglob("*")):
        if not p.is_file():
            continue
        rel = p.relative_to(assets_root)
        if rel.parts and rel.parts[0] == "vendor":
            continue
        stem = p.stem.lower()
        by_stem.setdefault(stem, []).append(str(p.relative_to(root)))
    for stem, files in sorted(by_stem.items()):
        if len(files) > 1:
            errors.append(
                f"duplicate Android asset stem '{stem}': {', '.join(files)} "
                "(Android resource names drop extensions; use distinct basenames)"
            )

# Agent entrypoint parity (CLAUDE.md and GEMINI.md delegate to @AGENTS.md)
for pointer in ("CLAUDE.md", "GEMINI.md"):
    p = root / pointer
    if not p.is_file():
        errors.append(f"missing {pointer} (must delegate to @AGENTS.md)")
    elif "@AGENTS.md" not in p.read_text(encoding="utf-8").splitlines():
        errors.append(f"{pointer} must include '@AGENTS.md'")

# Skill directory mirror symmetry (.agents/skills, .claude/skills, .cursor/skills)
skill_dirs = [root / ".agents/skills", root / ".claude/skills", root / ".cursor/skills"]
skill_sets = {}
for sd in skill_dirs:
    names = set()
    if sd.is_dir():
        for entry in sorted(sd.iterdir()):
            if entry.name.startswith("."):
                continue
            if entry.is_symlink() and not entry.exists():
                errors.append(f"broken skill symlink: {entry.relative_to(root)}")
                continue
            names.add(entry.name)
    skill_sets[str(sd.relative_to(root))] = names
all_skills = set().union(*skill_sets.values()) if skill_sets else set()
for rel_dir, names in skill_sets.items():
    missing = sorted(all_skills - names)
    if missing:
        errors.append(f"{rel_dir} missing mirrored skill(s): {', '.join(missing)}")

# Backticked repo-relative paths and source filenames in AGENTS.md and GEMINI.md must exist on disk.
prefixes = (
    "App/", "Packages/", "Scripts/", "apps/", "docs/", "spec/", "testdata/",
    ".github/", ".claude/", ".agents/", ".cursor/", ".githooks/",
    "project.yml", "README.md", "AGENTS.md", "CLAUDE.md", "GEMINI.md", ".swiftlint.yml",
)
source_exts = (".swift", ".ts", ".tsx", ".py", ".sh")
known_basenames = set()
for search_dir in ("App", "Packages", "Scripts", "apps/mobile/src", "apps/mobile/scripts", "docs/sync-design"):
    d = root / search_dir
    if not d.is_dir():
        continue
    for p in d.rglob("*"):
        if p.is_file() and p.suffix in source_exts:
            known_basenames.add(p.name)

code_span = re.compile(r"`([^`\n]+)`")
for doc_name in ("AGENTS.md", "GEMINI.md"):
    doc = root / doc_name
    if not doc.is_file():
        continue
    in_fence = False
    for lineno, line in enumerate(doc.read_text(encoding="utf-8").splitlines(), 1):
        if line.strip().startswith("```"):
            in_fence = not in_fence
            continue
        if in_fence:
            continue
        for match in code_span.finditer(line):
            token = match.group(1).strip()
            if not token or " " in token:
                continue
            if any(ch in token for ch in "*?<>…$"):
                continue
            if token == "Reader.xcodeproj" or token.startswith("build/") or token.startswith(".verify-evidence"):
                continue
            if token.startswith(prefixes):
                candidate = root / token.rstrip("/")
                if not candidate.exists():
                    errors.append(f"{doc_name}:{lineno}: referenced path does not exist: `{token}`")
            elif "/" not in token and token.endswith(source_exts):
                if token not in known_basenames:
                    errors.append(f"{doc_name}:{lineno}: referenced source file does not exist in repo: `{token}`")

if errors:
    for err in errors:
        print(f"  - {err}", file=sys.stderr)
    sys.exit(1)
PY
  pass "assets, agent entrypoints, skill mirrors, and doc paths"
else
  fail "assets / agent entrypoints / doc-path freshness check failed"
fi

# The feature index is executable documentation. Reject renamed suites, commands and paths.
python3 -B -m unittest Scripts.dev.test_workflow && pass "reader workflow and feature index" || fail "reader workflow tests failed"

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
