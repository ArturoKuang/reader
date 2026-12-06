#!/bin/bash
# check.sh: one command that runs the checks for a change and prints a short verdict.
#
#   Scripts/check.sh                 auto: pick checks from files changed vs main
#   Scripts/check.sh pr              PR tier: fast baseline (parallel) + diff-selected heavy checks
#   Scripts/check.sh --plan-pr       print/export PR check plan without running checks
#   Scripts/check.sh all             every check, including the app build
#   Scripts/check.sh full [--devices] [--live-sync]
#   Scripts/check.sh [--parallel] core sync ...
#
# Checks:
#   core    swift test, Packages/ReaderCore                    (~15 s; ~2 s cached)
#   sync    swift test, Packages/ReaderSync (live test skipped) (~20 s; ~3 s cached)
#   mobile  typecheck, tests, and lint in apps/mobile           (~10 s)
#   spec    sync spec schemas, fixtures, OpenAPI, and codegen   (~1 s)
#   corpus  verify tier S corpus hashes + ReaderTestSupport     (~5 s)
#   matrix  verify pairwise coverage in testdata/matrix.json    (~1 s)
#   synce2e fake HTTP sync server + Mac/Phone two-client tests  (~15 s)
#   app     xcodegen + Debug/Release xcodebuild + Release E2E driver proof (~60 s clean; ~15 s cached)
#   apptest hosted XCTest integration + deallocation suite      (~60 s)
#   e2e     Mac E2E flows & leaks (when Scripts/e2e.sh exists)  (~5 min)
#   bench   ReaderBench unit tests + core regression benchmarks (~30 s)
#   perf    app-level timing flows (when Tests/E2E/flows/perf exists)
#
# Full logs go to $READER_CHECK_LOG_DIR (default $TMPDIR/reader-check). Only failures print.
# Exit status is non-zero if any check failed, or if a check you named could not run.
# Works with macOS's bash 3.2.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_ROOT="${TMPDIR:-/tmp}"; TMP_ROOT="${TMP_ROOT%/}"
LOG_DIR="${READER_CHECK_LOG_DIR:-$TMP_ROOT/reader-check}"
SPEC_PY="${READER_SPEC_PYTHON:-python3}"
mkdir -p "$LOG_DIR"

FAST_CHECKS="core sync mobile spec corpus matrix synce2e"
GUI_CHECKS="app apptest e2e"
PERF_CHECKS="bench perf"

HAS_E2E=0; [ -x "$ROOT/Scripts/e2e.sh" ] && HAS_E2E=1
HAS_PERF=0; [ -d "$ROOT/Tests/E2E/flows/perf" ] && HAS_PERF=1

SELECTED=""
EXPLICIT=0
PARALLEL=0
PLAN_ONLY=0
FULL_MODE=0
FULL_DEVICES=0
FULL_LIVE_SYNC=0
SUGGEST_FULL=""
DOCS_ONLY=0
RUN_RELEASE_GUARD=1
RUN_E2E_UNIT_TESTS=1
RUN_BENCH_UNIT_TESTS=1
RESULTS=""
FAILED=0
SKIPPED=0

usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; }

add() {
  for t in "$@"; do
    case " $SELECTED " in *" $t "*) ;; *) SELECTED="$SELECTED $t" ;; esac
  done
}

resolve_diff_base() {
  # On GitHub Actions pull_request events, actions/checkout checks out refs/pull/<N>/merge
  # where HEAD^1 is the current base branch tip and HEAD^2 is the PR head. Diffing against
  # HEAD^1 avoids stale github.event.pull_request.base.sha pulling unrelated main commits
  # into the PR diff when main advances while the PR is open.
  if [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ] && git -C "$ROOT" rev-parse --verify HEAD^2 >/dev/null 2>&1; then
    git -C "$ROOT" rev-parse HEAD^1
    return
  fi
  if [ -n "${READER_DIFF_BASE:-}" ] && git -C "$ROOT" rev-parse --verify "$READER_DIFF_BASE" >/dev/null 2>&1; then
    git -C "$ROOT" merge-base HEAD "$READER_DIFF_BASE" 2>/dev/null || printf '%s\n' "$READER_DIFF_BASE"
    return
  fi
  if git -C "$ROOT" rev-parse --verify origin/main >/dev/null 2>&1; then
    git -C "$ROOT" merge-base HEAD origin/main 2>/dev/null || true
    return
  fi
  if git -C "$ROOT" rev-parse --verify github/main >/dev/null 2>&1; then
    git -C "$ROOT" merge-base HEAD github/main 2>/dev/null || true
    return
  fi
}

list_changed_files() {
  local base="$1"
  {
    git -C "$ROOT" diff --name-only "$base"
    git -C "$ROOT" ls-files --others --exclude-standard
  } | sort -u
}

# Detect areas where regressions may not show up on tier S books (spec §11).
check_full_suggestion() {
  local files="$1" reasons="" f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      App/Reader/PDFContainerViewController*|App/Reader/WebDocumentContainerViewController*|App/Reader/WebAnnotationScript*|App/Reader/WebTTSScript*)
        case "$reasons" in *"PDF/web rendering"*) ;; *) reasons="${reasons:+$reasons, }PDF/web rendering" ;; esac ;;
      Packages/ReaderCore/Sources/ReaderCore/Reanchor.swift|Packages/ReaderCore/Sources/ReaderCore/EPUBCFI.swift)
        case "$reasons" in *"anchoring"*) ;; *) reasons="${reasons:+$reasons, }anchoring" ;; esac ;;
      Packages/ReaderCore/Sources/ReaderCore/EPUB.swift|Packages/ReaderCore/Sources/ReaderCore/ZipArchive.swift)
        case "$reasons" in *"EPUB/ZIP reading"*) ;; *) reasons="${reasons:+$reasons, }EPUB/ZIP reading" ;; esac ;;
      Packages/ReaderCore/Sources/ReaderCore/Markdown*.swift|Packages/ReaderCore/Sources/ReaderCore/SyntaxHighlighter.swift|Packages/ReaderCore/Sources/ReaderCore/LaTeXMathRenderer.swift)
        case "$reasons" in *"Markdown rendering"*) ;; *) reasons="${reasons:+$reasons, }Markdown rendering" ;; esac ;;
      Packages/ReaderSync/*|apps/mobile/src/sync/*)
        case "$reasons" in *"sync"*) ;; *) reasons="${reasons:+$reasons, }sync" ;; esac ;;
      *TTS*|*Kokoro*)
        case "$reasons" in *"Read Aloud"*) ;; *) reasons="${reasons:+$reasons, }Read Aloud" ;; esac ;;
    esac
  done <<EOF
$files
EOF
  SUGGEST_FULL="$reasons"
}

# Map changed paths to checks. Keep in sync with the "Checks" table in AGENTS.md.
auto_select() {
  local base files f
  base="$(resolve_diff_base)"
  if [ -z "$base" ]; then
    echo "auto: no main branch to diff against; running fast checks"
    # shellcheck disable=SC2086
    add $FAST_CHECKS
    return
  fi
  files="$(list_changed_files "$base")"
  check_full_suggestion "$files"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      testdata/matrix.json|Scripts/matrix-plan.py) add matrix ;;
      testdata/*) add corpus apptest ;;
      Scripts/make-corpus.swift|Scripts/CorpusTool/*|Packages/ReaderTestSupport/*) add corpus ;;
      docs/sync-design/spec/fixtures/*) add core sync mobile spec ;;
      *.md) ;;
      Packages/ReaderCore/*) add core sync bench app; [ "$HAS_PERF" = 1 ] && add perf ;;
      Packages/ReaderSync/*) add sync synce2e bench app ;;
      Packages/ReaderBench/*|Scripts/bench.sh) add bench ;;
      perf/*|Scripts/perf.sh) add bench; [ "$HAS_PERF" = 1 ] && add perf ;;
      Tests/E2E/flows/perf/*) [ "$HAS_PERF" = 1 ] && add perf ;;
      Tests/E2E/*|Packages/ReaderE2E/*|Scripts/e2e.sh) [ "$HAS_E2E" = 1 ] && add e2e ;;
      App/ReaderAppTests/*|Scripts/apptest.sh) add apptest ;;
      App/Reader/*|project.yml) add app apptest; [ "$HAS_E2E" = 1 ] && add e2e; [ "$HAS_PERF" = 1 ] && add perf ;;
      Packages/ReaderKokoro/*|App/*|Scripts/check-release-driver.sh) add app; [ "$HAS_PERF" = 1 ] && add perf ;;
      apps/mobile/src/sync/*|apps/mobile/scripts/fake-sync-server.ts|apps/mobile/scripts/synce2e-scenario.ts) add mobile synce2e ;;
      apps/mobile/*) add mobile ;;
      docs/sync-design/spec/*) add spec synce2e ;;
      docs/sync-design/*) add spec ;;
      Scripts/synce2e.sh) add synce2e ;;
      spec/*) add core mobile ;;
    esac
  done <<EOF
$files
EOF
  if [ -z "$SELECTED" ]; then
    echo "auto: nothing to check for these changes (docs, scripts, or CI only)."
    echo "      Run 'Scripts/check.sh all' to run every check anyway."
    exit 0
  fi
  echo "auto: changes since $(git -C "$ROOT" rev-parse --short "$base") select:$SELECTED"
  if [ -n "$SUGGEST_FULL" ]; then
    echo "tip:  changes touch $SUGGEST_FULL; consider running 'Scripts/check.sh full' or adding the 'full' PR label."
  fi
}

# PR tier (spec §11 & §12): docs-only PRs stay fast; code PRs run the fast baseline in parallel
# plus only the heavier checks (app, apptest, e2e, bench, perf) called for by the changed files.
pr_select() {
  local base files f non_doc=0 changed_count=0 has_spec_doc=0
  EXPLICIT=1
  PARALLEL=1
  base="$(resolve_diff_base)"
  if [ -z "$base" ]; then
    echo "pr: no diff base available; failing closed by selecting full PR suite"
    # shellcheck disable=SC2086
    add $FAST_CHECKS app apptest bench
    [ "$HAS_E2E" = 1 ] && add e2e
    [ "$HAS_PERF" = 1 ] && add perf
    write_pr_plan "none" 0
    return
  fi

  files="$(list_changed_files "$base")"
  check_full_suggestion "$files"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    changed_count=$((changed_count + 1))
    case "$f" in
      docs/sync-design/spec/fixtures/*|testdata/*)
        non_doc=1 ;;
      docs/sync-design/*.md)
        has_spec_doc=1 ;;
      *.md)
        ;;
      *)
        non_doc=1 ;;
    esac
  done <<EOF
$files
EOF

  if [ "$changed_count" -gt 0 ] && [ "$non_doc" -eq 0 ]; then
    DOCS_ONLY=1
    add matrix
    [ "$has_spec_doc" -eq 1 ] && add spec
    echo "pr: docs-only diff ($changed_count files vs $(git -C "$ROOT" rev-parse --short "$base")); running lightweight checks:$SELECTED"
    write_pr_plan "$(git -C "$ROOT" rev-parse --short "$base")" "$changed_count"
    return
  fi

  # Non-docs PR: always run all fast checks (they execute in parallel in ~15-20s with caches).
  # Narrow Release build + E2E symbol guard on PRs to build/E2E/entitlements changes (release-main.yml
  # always enforces it before packaging any release).
  RUN_RELEASE_GUARD=0
  RUN_E2E_UNIT_TESTS=0
  RUN_BENCH_UNIT_TESTS=0
  # shellcheck disable=SC2086
  add $FAST_CHECKS

  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      project.yml|App/Reader/E2E/*|App/Reader/AppDelegate.swift|App/Reader/main.swift|App/Reader/Reader.entitlements|Scripts/check-release-driver.sh|Scripts/package-macos.sh|.github/workflows/release-main.yml)
        RUN_RELEASE_GUARD=1 ;;
    esac
    case "$f" in
      Packages/ReaderCore/Tests/*|Packages/ReaderSync/Tests/*) ;;
      Packages/ReaderE2E/*|Packages/ReaderCore/*|Packages/ReaderTestSupport/*|Scripts/e2e.sh|Scripts/check.sh)
        RUN_E2E_UNIT_TESTS=1 ;;
    esac
    case "$f" in
      Packages/ReaderCore/Tests/*|Packages/ReaderSync/Tests/*) ;;
      Packages/ReaderBench/*|Packages/ReaderCore/*|Packages/ReaderTestSupport/*|Scripts/bench.sh|Scripts/perf.sh|Scripts/check.sh)
        RUN_BENCH_UNIT_TESTS=1 ;;
    esac
    case "$f" in
      testdata/matrix.json|Scripts/matrix-plan.py|Packages/ReaderCore/Tests/*|Packages/ReaderSync/Tests/*) ;;
      testdata/*)
        add app apptest
        [ "$HAS_E2E" = 1 ] && add e2e ;;
      Packages/ReaderCore/*)
        add app apptest bench
        [ "$HAS_PERF" = 1 ] && add perf ;;
      Packages/ReaderSync/*)
        add app apptest bench ;;
      Packages/ReaderBench/*|Scripts/bench.sh)
        add bench ;;
      perf/*|Scripts/perf.sh)
        add bench
        [ "$HAS_PERF" = 1 ] && add perf ;;
      Tests/E2E/flows/perf/*)
        [ "$HAS_PERF" = 1 ] && add perf ;;
      Tests/E2E/*|Packages/ReaderE2E/*|Scripts/e2e.sh)
        add app
        [ "$HAS_E2E" = 1 ] && add e2e ;;
      App/ReaderAppTests/*|Scripts/apptest.sh)
        add app apptest ;;
      App/Reader/*|project.yml)
        add app apptest
        [ "$HAS_E2E" = 1 ] && add e2e
        [ "$HAS_PERF" = 1 ] && add perf ;;
      Packages/ReaderKokoro/*|App/*|Scripts/check-release-driver.sh)
        add app
        [ "$HAS_PERF" = 1 ] && add perf ;;
      Scripts/check.sh|Scripts/ci/*|.github/workflows/checks.yml|.github/workflows/full.yml)
        add app apptest ;;
    esac
  done <<EOF
$files
EOF

  local short_base
  short_base="$(git -C "$ROOT" rev-parse --short "$base")"
  echo "pr: changes ($changed_count files vs $short_base) select:$SELECTED"
  if [ -n "$SUGGEST_FULL" ]; then
    echo "tip: changes touch $SUGGEST_FULL; consider adding the 'full' PR label or running 'Scripts/check.sh full'."
  fi
  write_pr_plan "$short_base" "$changed_count"
}

write_pr_plan() {
  local short_base="$1" changed_count="$2"
  local fast_sel="" t run_app=false run_apptest=false run_e2e=false run_bench=false run_perf=false
  for t in $FAST_CHECKS; do
    case " $SELECTED " in *" $t "*) fast_sel="${fast_sel:+$fast_sel }$t" ;; esac
  done
  case " $SELECTED " in *" app "*) run_app=true ;; esac
  case " $SELECTED " in *" apptest "*) run_apptest=true ;; esac
  case " $SELECTED " in *" e2e "*) run_e2e=true ;; esac
  case " $SELECTED " in *" bench "*) run_bench=true ;; esac
  case " $SELECTED " in *" perf "*) run_perf=true ;; esac

  # shellcheck disable=SC2086
  python3 - "$LOG_DIR/plan.json" "$short_base" "$changed_count" "$DOCS_ONLY" "$SUGGEST_FULL" "$HAS_E2E" "$HAS_PERF" $SELECTED <<'PY'
import json, pathlib, sys
out = pathlib.Path(sys.argv[1])
data = {
    "base": sys.argv[2],
    "changed_count": int(sys.argv[3]),
    "docs_only": sys.argv[4] == "1",
    "suggest_full": sys.argv[5],
    "has_e2e": sys.argv[6] == "1",
    "has_perf": sys.argv[7] == "1",
    "selected": sys.argv[8:],
}
out.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY

  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
      echo "fast_checks=$fast_sel"
      echo "run_app=$run_app"
      echo "run_release_guard=$([ "$RUN_RELEASE_GUARD" = 1 ] && echo true || echo false)"
      echo "run_e2e_unit_tests=$([ "$RUN_E2E_UNIT_TESTS" = 1 ] && echo true || echo false)"
      echo "run_bench_unit_tests=$([ "$RUN_BENCH_UNIT_TESTS" = 1 ] && echo true || echo false)"
      echo "run_apptest=$run_apptest"
      echo "run_e2e=$run_e2e"
      echo "run_bench=$run_bench"
      echo "run_perf=$run_perf"
      echo "docs_only=$([ "$DOCS_ONLY" = 1 ] && echo true || echo false)"
      echo "suggest_full=$SUGGEST_FULL"
    } >> "$GITHUB_OUTPUT"
  fi
}

record_jsonl() {
  local name="$1" status="$2" secs="$3" detail="$4"
  python3 - "$LOG_DIR/results.jsonl" "$name" "$status" "$secs" "$detail" <<'PY'
import json, sys
path, name, status, secs, detail = sys.argv[1:6]
row = {"name": name, "status": status, "seconds": int(secs) if secs.isdigit() else None, "detail": detail}
with open(path, "a", encoding="utf-8") as fh:
    fh.write(json.dumps(row) + "\n")
PY
}

record() {
  local name="$1" status="$2" msg="$3" secs="${4:-}" detail="${5:-}"
  RESULTS="$RESULTS$(printf '%-7s %-5s %s' "$name" "$status" "$msg")"$'\n'
  record_jsonl "$name" "$status" "$secs" "$detail"
}

# A missing tool fails a check you named, and skips one that auto or all picked.
missing() {
  local name="$1" why="$2"
  if [ "$EXPLICIT" = 1 ]; then
    record "$name" FAIL "cannot run: $why" "" "$why"; FAILED=$((FAILED + 1))
  else
    record "$name" SKIP "not verified: $why" "" "$why"; SKIPPED=$((SKIPPED + 1))
  fi
}

blocked_by_sandbox() {
  grep -Eq 'sandbox_apply: Operation not permitted|permission to save the file|listen EPERM|syscall: .listen' "$1"
}

# Print what failed: named test/flow/metric failures first (Scripts/ci/failure-lines.py drops
# compiler warnings and unified-log noise that used to fill every slot), then the log's tail.
# Also saves the lines to <check>.failures.txt for the job summary.
excerpt() {
  local log="$1" name="${2:-}" lines
  lines=$(python3 "$ROOT/Scripts/ci/failure-lines.py" "$log" --root "$ROOT" --max 20 2>&1) || true
  printf '%s\n' "$lines"
  [ -n "$name" ] && printf '%s\n' "$lines" > "$LOG_DIR/$name.failures.txt"
  echo "   -- last lines:"
  tail -12 "$log" | sed "s#$ROOT/##g" | cut -c1-300
}

# One short line naming the first failure, for the summary table's Notes column.
failure_detail() {
  local log="$1" status="$2" first
  first=$(python3 "$ROOT/Scripts/ci/failure-lines.py" "$log" --root "$ROOT" --detail 2>/dev/null) || first=""
  if [ -n "$first" ]; then
    printf 'exit %s: %s' "$status" "$first"
  else
    printf 'exit %s (see %s)' "$status" "$(basename "$log")"
  fi
}

gh_group_start() { [ "${GITHUB_ACTIONS:-}" = "true" ] && echo "::group::$1" || true; }
gh_group_end() { [ "${GITHUB_ACTIONS:-}" = "true" ] && echo "::endgroup::" || true; }

run() {
  local name="$1"; shift
  local log="$LOG_DIR/$name.log" start status secs
  gh_group_start "check: $name"
  echo "==> $name"
  start=$(date +%s)
  ( "$@" ) >"$log" 2>&1
  status=$?
  secs=$(( $(date +%s) - start ))
  if [ $status -eq 0 ]; then
    echo "    $name: PASS (${secs}s)"
    gh_group_end
    record "$name" PASS "${secs}s" "$secs" ""
    return
  fi
  FAILED=$((FAILED + 1))
  if blocked_by_sandbox "$log"; then
    echo "-- $name could not run: the shell's sandbox blocked the toolchain (see $log)."
    echo "   SwiftPM, xcodebuild, and tsx must run outside an agent sandbox. Rerun with it off."
    gh_group_end
    record "$name" FAIL "blocked by a sandbox, not a code failure. Rerun outside it. log: $log" "$secs" "blocked by sandbox"
    return
  fi
  echo "-- $name failed (exit $status). Error lines, then the end of $log:"
  excerpt "$log" "$name"
  gh_group_end
  record "$name" FAIL "${secs}s, log: $log" "$secs" "$(failure_detail "$log" "$status")"
}

swift_test_pkg() {
  local pkg="$1" cache_key="$2"
  if [ -n "${READER_SWIFTPM_CACHE:-}" ]; then
    swift test --parallel --package-path "$pkg" --scratch-path "$READER_SWIFTPM_CACHE/$cache_key"
  else
    swift test --parallel --package-path "$pkg"
  fi
}

check_core() { FORMAL_CASES="${FORMAL_CASES:-200}" FORMAL_SEED="${FORMAL_SEED:-1337}" swift_test_pkg "$ROOT/Packages/ReaderCore" "ReaderCore"; }
check_sync() { FORMAL_CASES="${FORMAL_CASES:-200}" FORMAL_SEED="${FORMAL_SEED:-1337}" swift_test_pkg "$ROOT/Packages/ReaderSync" "ReaderSync"; }

check_mobile() {
  local m="$ROOT/apps/mobile"
  local cache_dir="${READER_MOBILE_CACHE_DIR:-$TMP_ROOT/reader-mobile-cache}"
  mkdir -p "$cache_dir/jest" "$cache_dir/eslint"
  local tmp_dir p_tsc p_tsx p_jest p_lint st=0
  tmp_dir="$(mktemp -d "$TMP_ROOT/reader-mobile-check.XXXXXX")"
  ( cd "$m" && ./node_modules/.bin/tsc --noEmit --incremental --tsBuildInfoFile "$cache_dir/tsconfig.tsbuildinfo" ) >"$tmp_dir/tsc.log" 2>&1 & p_tsc=$!
  ( cd "$m" && ./node_modules/.bin/tsx --test src/contract/*.test.ts src/highlight/*.test.ts src/formal/*.test.ts ) >"$tmp_dir/tsx.log" 2>&1 & p_tsx=$!
  ( cd "$m" && ./node_modules/.bin/jest --watchman=false --ci --maxWorkers=4 --testTimeout=15000 --cacheDirectory "$cache_dir/jest" ) >"$tmp_dir/jest.log" 2>&1 & p_jest=$!
  ( cd "$m" && ./node_modules/.bin/eslint . --cache --cache-location "$cache_dir/eslint/cache" ) >"$tmp_dir/lint.log" 2>&1 & p_lint=$!

  local name pid log rc
  for pair in "typecheck:$p_tsc:$tmp_dir/tsc.log" "tsx-tests:$p_tsx:$tmp_dir/tsx.log" "jest:$p_jest:$tmp_dir/jest.log" "lint:$p_lint:$tmp_dir/lint.log"; do
    name="${pair%%:*}"
    local rest="${pair#*:}"
    pid="${rest%%:*}"
    log="${rest#*:}"
    rc=0
    wait "$pid" || rc=$?
    echo "==> [mobile] $name (exit $rc)"
    cat "$log"
    if [ "$rc" -ne 0 ]; then
      st=1
    fi
  done
  rm -rf "$tmp_dir"
  return "$st"
}

check_spec() {
  local tools="$ROOT/docs/sync-design/tools" regen
  "$SPEC_PY" -I "$tools/validate.py" "$ROOT/docs/sync-design/spec" || return 1
  regen="$(mktemp -d "$TMP_ROOT/reader-schemas.XXXXXX")"
  "$SPEC_PY" -I "$tools/make_schemas.py" "$regen" >/dev/null || return 1
  if ! diff -r "$regen" "$ROOT/docs/sync-design/spec/schemas"; then
    echo "error: spec/schemas differ from make_schemas.py output. Edit make_schemas.py, then run it."
    rm -rf "$regen"; return 1
  fi
  rm -rf "$regen"
  echo "schemas match make_schemas.py"
}

check_corpus() {
  local tmp_log
  tmp_log="$(mktemp "${TMPDIR:-/tmp}/reader-corpus-check.XXXXXX")"
  local bin=""
  if [ -n "${READER_SWIFTPM_CACHE:-}" ]; then
    bin="$READER_SWIFTPM_CACHE/CorpusTool/debug/ReaderCorpus"
  else
    bin="$ROOT/build/corpus-tool/debug/ReaderCorpus"
  fi
  local corpus_fresh=0
  if [ -x "$bin" ] && [ -z "$(find "$ROOT/Scripts/CorpusTool/Package.swift" "$ROOT/Scripts/CorpusTool/Sources" \
      "$ROOT/Packages/ReaderCore/Package.swift" "$ROOT/Packages/ReaderCore/Sources" \
      "$ROOT/Packages/ReaderTestSupport/Package.swift" "$ROOT/Packages/ReaderTestSupport/Sources" \
      -type f -newer "$bin" -print -quit 2>/dev/null)" ]; then
    corpus_fresh=1
  fi
  if [ "$corpus_fresh" = 1 ]; then
    "$bin" "$ROOT" --check >"$tmp_log" 2>&1 &
  else
    "$ROOT/Scripts/make-corpus.swift" --check >"$tmp_log" 2>&1 &
  fi
  local pid_make=$!
  local rc_test=0
  swift_test_pkg "$ROOT/Packages/ReaderTestSupport" "ReaderTestSupport" || rc_test=$?
  local rc_make=0
  wait "$pid_make" || rc_make=$?
  cat "$tmp_log"
  rm -f "$tmp_log"
  [ "$rc_make" -eq 0 ] && [ "$rc_test" -eq 0 ]
}

check_matrix() {
  python3 "$ROOT/Scripts/matrix-plan.py" --check
}

check_synce2e() { "$ROOT/Scripts/synce2e.sh"; }

check_bench() {
  if [ "${READER_SKIP_BENCH_UNIT_TESTS:-0}" != "1" ]; then
    swift_test_pkg "$ROOT/Packages/ReaderBench" "ReaderBench-test" || return 1
  fi
  if [ "$FULL_MODE" = 1 ]; then
    "$ROOT/Scripts/bench.sh" --all
  else
    "$ROOT/Scripts/bench.sh"
  fi
}

check_app() {
  local derived="${READER_BUILD_DIR:-$ROOT/build}"
  local pkg_args=()
  if [ -n "${READER_SOURCE_PACKAGES_DIR:-}" ]; then
    pkg_args=(-clonedSourcePackagesDirPath "$READER_SOURCE_PACKAGES_DIR")
    if [ -d "$READER_SOURCE_PACKAGES_DIR/checkouts" ]; then
      pkg_args+=(-onlyUsePackageVersionsFromResolvedFile)
    fi
  fi
  "$ROOT/Scripts/ci/ensure-xcodeproj.sh" || return 1
  if [ "${READER_APP_BUILD_FOR_TESTING:-0}" = "1" ]; then
    xcodebuild -project "$ROOT/Reader.xcodeproj" -scheme ReaderTests -configuration Debug \
      -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
      ${pkg_args[@]+"${pkg_args[@]}"} \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- build-for-testing || return 1
  else
    xcodebuild -project "$ROOT/Reader.xcodeproj" -scheme Reader -configuration Debug \
      -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
      ${pkg_args[@]+"${pkg_args[@]}"} \
      CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- build || return 1
  fi
  if [ "${READER_SKIP_RELEASE_CHECK:-0}" = "1" ]; then
    echo "app: skipping Release build on PR (no E2E/build-config files changed; release-main.yml enforces before release)"
    return 0
  fi
  xcodebuild -project "$ROOT/Reader.xcodeproj" -scheme Reader -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
    ${pkg_args[@]+"${pkg_args[@]}"} \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- build || return 1
  "$ROOT/Scripts/check-release-driver.sh" "$derived/Build/Products/Release/Reader.app"
}

check_apptest() {
  READER_CHECK_LOG_DIR="$LOG_DIR" "$ROOT/Scripts/apptest.sh"
}

check_e2e() {
  [ "$HAS_E2E" = 1 ] || { echo "error: Scripts/e2e.sh not found" >&2; return 1; }
  if [ "${READER_SKIP_E2E_UNIT_TESTS:-0}" != "1" ]; then
    swift_test_pkg "$ROOT/Packages/ReaderE2E" "ReaderE2E" || return 1
  fi
  if [ "$FULL_MODE" = 1 ]; then
    READER_CHECK_LOG_DIR="$LOG_DIR" "$ROOT/Scripts/e2e.sh" --include-tags full
  else
    READER_CHECK_LOG_DIR="$LOG_DIR" "$ROOT/Scripts/e2e.sh"
  fi
}

check_perf() {
  [ "$HAS_PERF" = 1 ] || { echo "error: Tests/E2E/flows/perf not found" >&2; return 1; }
  if [ "$FULL_MODE" = 1 ]; then
    READER_CHECK_LOG_DIR="$LOG_DIR" "$ROOT/Scripts/perf.sh" --app --full
  else
    READER_CHECK_LOG_DIR="$LOG_DIR" "$ROOT/Scripts/perf.sh" --app --tier S
  fi
}

check_prereqs() {
  case "$1" in
    core|sync|corpus|bench)
      command -v swift >/dev/null || { echo "swift not found"; return 1; } ;;
    matrix)
      command -v python3 >/dev/null || { echo "python3 not found"; return 1; } ;;
    mobile)
      command -v npm >/dev/null || { echo "npm not found"; return 1; }
      [ -d "$ROOT/apps/mobile/node_modules" ] || { echo "run: npm ci --prefix apps/mobile"; return 1; } ;;
    spec)
      "$SPEC_PY" -c 'import jsonschema, referencing, openapi_spec_validator, yaml' 2>/dev/null || {
        echo "needs jsonschema referencing openapi-spec-validator pyyaml (pip install, or set READER_SPEC_PYTHON)"; return 1; } ;;
    synce2e)
      command -v swift >/dev/null || { echo "swift not found"; return 1; }
      command -v npm >/dev/null || { echo "npm not found"; return 1; }
      [ -d "$ROOT/apps/mobile/node_modules" ] || { echo "run: npm ci --prefix apps/mobile"; return 1; } ;;
    app|apptest)
      command -v xcodegen >/dev/null || { echo "run: brew install xcodegen"; return 1; }
      command -v xcodebuild >/dev/null || { echo "xcodebuild not found (install Xcode)"; return 1; } ;;
    e2e)
      [ "$HAS_E2E" = 1 ] || { echo "Scripts/e2e.sh not present"; return 1; }
      command -v swift >/dev/null || { echo "swift not found"; return 1; }
      command -v xcodebuild >/dev/null || { echo "xcodebuild not found (install Xcode)"; return 1; } ;;
    perf)
      [ "$HAS_PERF" = 1 ] || { echo "Tests/E2E/flows/perf not present"; return 1; }
      command -v swift >/dev/null || { echo "swift not found"; return 1; }
      command -v xcodebuild >/dev/null || { echo "xcodebuild not found (install Xcode)"; return 1; } ;;
  esac
  return 0
}

run_target() {
  local name="$1" why
  if ! why="$(check_prereqs "$name")"; then
    missing "$name" "$why"
    return
  fi
  run "$name" "check_$name"
}

run_parallel_group() {
  local targets="$1" t why pids="" ran="" running=0 max_jobs="${READER_CHECK_JOBS:-6}"
  case " $targets " in
    *" mobile "*) export READER_SYNCE2E_SKIP_TYPECHECK=1 ;;
  esac
  for t in $targets; do
    if ! why="$(check_prereqs "$t")"; then
      missing "$t" "$why"
      continue
    fi
    # Cap concurrent jobs so cold Swift compiles never starve Jest's test timeouts.
    while [ "$running" -ge "$max_jobs" ]; do
      local next_pids="" p alive=0
      for p in $pids; do
        if kill -0 "$p" 2>/dev/null; then
          next_pids="$next_pids $p"
          alive=$((alive + 1))
        else
          wait "$p" || true
        fi
      done
      pids="$next_pids"
      running=$alive
      [ "$running" -ge "$max_jobs" ] && sleep 0.2
    done
    ran="$ran $t"
    local log="$LOG_DIR/$t.log" meta="$LOG_DIR/.meta.$t"
    rm -f "$meta"
    echo "==> $t (parallel)"
    (
      start=$(date +%s)
      "check_$t" >"$log" 2>&1
      st=$?
      secs=$(( $(date +%s) - start ))
      printf '%s %s\n' "$st" "$secs" > "$meta"
    ) &
    pids="$pids $!"
    running=$((running + 1))
  done

  for pid in $pids; do
    wait "$pid" || true
  done

  for t in $ran; do
    local log="$LOG_DIR/$t.log" meta="$LOG_DIR/.meta.$t" st=1 secs=0
    if [ -f "$meta" ]; then
      read -r st secs < "$meta" || true
      rm -f "$meta"
    fi
    if [ "$st" -eq 0 ]; then
      echo "    $t: PASS (${secs}s)"
      record "$t" PASS "${secs}s" "$secs" ""
    else
      FAILED=$((FAILED + 1))
      gh_group_start "FAIL: $t (${secs}s)"
      if blocked_by_sandbox "$log"; then
        echo "-- $t could not run: the shell's sandbox blocked the toolchain (see $log)."
        echo "   SwiftPM, xcodebuild, and tsx must run outside an agent sandbox. Rerun with it off."
        record "$t" FAIL "blocked by a sandbox, not a code failure. Rerun outside it. log: $log" "$secs" "blocked by sandbox"
      else
        echo "-- $t failed (exit $st). Error lines, then the end of $log:"
        excerpt "$log" "$t"
        record "$t" FAIL "${secs}s, log: $log" "$secs" "$(failure_detail "$log" "$st")"
      fi
      gh_group_end
    fi
  done
}

if [ $# -eq 0 ]; then set -- auto; fi
while [ $# -gt 0 ]; do
  arg="$1"
  case "$arg" in
    -h|--help|help) usage; exit 0 ;;
    --parallel) PARALLEL=1 ;;
    --plan-pr) PLAN_ONLY=1; pr_select ;;
    --devices) FULL_DEVICES=1 ;;
    --live-sync) FULL_LIVE_SYNC=1 ;;
    auto) auto_select ;;
    pr) pr_select ;;
    all)
      PARALLEL=1
      # shellcheck disable=SC2086
      add $FAST_CHECKS app apptest bench
      [ "$HAS_E2E" = 1 ] && add e2e
      [ "$HAS_PERF" = 1 ] && add perf
      ;;
    full)
      FULL_MODE=1
      PARALLEL=1
      # shellcheck disable=SC2086
      add $FAST_CHECKS app apptest bench
      [ "$HAS_E2E" = 1 ] && add e2e
      [ "$HAS_PERF" = 1 ] && add perf
      ;;
    core|sync|mobile|spec|corpus|matrix|synce2e|bench|app|apptest|e2e|perf)
      EXPLICIT=1; add "$arg" ;;
    *) echo "unknown check: $arg" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [ "$PLAN_ONLY" = 1 ]; then
  exit 0
fi

# 1. Fast checks (parallel when --parallel / pr / all / full and >=2 fast checks selected).
FAST_SELECTED=""
FAST_COUNT=0
for t in $FAST_CHECKS; do
  case " $SELECTED " in *" $t "*) FAST_SELECTED="${FAST_SELECTED:+$FAST_SELECTED }$t"; FAST_COUNT=$((FAST_COUNT + 1)) ;; esac
done
if [ "$FAST_COUNT" -gt 0 ]; then
  if [ "$PARALLEL" = 1 ] && [ "$FAST_COUNT" -gt 1 ]; then
    run_parallel_group "$FAST_SELECTED"
  else
    for t in $FAST_SELECTED; do run_target "$t"; done
  fi
fi

# 2. Full-tier corpus generation before heavy checks.
if [ "$FULL_MODE" = 1 ]; then
  run "corpus-L" "$ROOT/Scripts/make-corpus.swift" --tier L
fi

# 3. Sequential Xcode / GUI checks (never overlap on Reader.xcodeproj or GUI focus).
for t in $GUI_CHECKS; do
  case " $SELECTED " in *" $t "*) run_target "$t" ;; esac
done

# 4. Exclusive performance checks (never run in parallel with any other job).
for t in $PERF_CHECKS; do
  case " $SELECTED " in *" $t "*) run_target "$t" ;; esac
done

# 5. Optional full-tier extras (--devices / --live-sync).
if [ "$FULL_MODE" = 1 ] && [ "$FULL_DEVICES" = 1 ]; then
  run "phone-e2e" "$ROOT/Scripts/phone-e2e.sh" --devices
  run "phone-perf" "$ROOT/Scripts/phone-perf.sh" --devices
fi
if [ "$FULL_MODE" = 1 ] && [ "$FULL_LIVE_SYNC" = 1 ]; then
  run "live-sync" "$ROOT/Scripts/live-taildrive-sync.sh"
fi

echo
echo "== summary (logs in $LOG_DIR)"
printf '%s' "$RESULTS"
if [ $FAILED -gt 0 ]; then
  echo "check: FAIL ($FAILED failed, $SKIPPED skipped)"
  exit 1
fi
if [ $SKIPPED -gt 0 ]; then
  echo "check: pass, but $SKIPPED skipped and NOT verified (see above)"
else
  echo "check: pass"
fi
