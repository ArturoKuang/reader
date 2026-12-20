#!/bin/bash
# check.sh: one command that runs the checks for a change and prints a short verdict.
#
#   Scripts/check.sh                 auto: pick checks from files changed vs main
#   Scripts/check.sh pr              PR tier: fast baseline (parallel) + diff-selected GUI checks
#   Scripts/check.sh --plan-pr       print/export PR check plan without running checks
#   Scripts/check.sh all             every check, including app build + hosted apptest
#   Scripts/check.sh [--parallel] core sync ...
#
# Checks:
#   lint    gitleaks, shellcheck, swiftlint, codegen, boundaries (~3 s)
#   core    swift test, Packages/ReaderCore                    (~15 s; ~2 s cached)
#   sync    swift test, Packages/ReaderSync (live test skipped) (~20 s; ~3 s cached)
#   mobile  typecheck, tests (+formal), and lint in apps/mobile (~10 s)
#   spec    sync spec schemas and fixtures validation           (~1 s)
#   corpus  verify tier S corpus hashes + ReaderTestSupport     (~5 s)
#   synce2e fake HTTP sync server + Mac/Phone two-client tests  (~15 s)
#   app     xcodegen + Debug/Release xcodebuild + Release guard (~60 s clean; ~15 s cached)
#   apptest hosted XCTest integration + deallocation suite      (~50 s)
#
# Full logs go to $READER_CHECK_LOG_DIR (default build/reader-check). Only failures print.
# Works with macOS's bash 3.2.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP_ROOT="${TMPDIR:-/tmp}"; TMP_ROOT="${TMP_ROOT%/}"
LOG_DIR="${READER_CHECK_LOG_DIR:-$ROOT/build/reader-check}"
SPEC_PY="${READER_SPEC_PYTHON:-python3}"
if [ -z "${READER_SPEC_PYTHON:-}" ] && [ -x "$ROOT/build/deps/spec-venv/bin/python" ]; then
  SPEC_PY="$ROOT/build/deps/spec-venv/bin/python"
fi
mkdir -p "$LOG_DIR"

FAST_CHECKS="lint core sync mobile spec corpus synce2e"
GUI_CHECKS="app apptest"

SELECTED=""
EXPLICIT=0
PARALLEL=0
PLAN_ONLY=0
DOCS_ONLY=0
RUN_RELEASE_GUARD=1
RESULTS=""
FAILED=0
SKIPPED=0

usage() { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; }

add() {
  for t in "$@"; do
    case " $SELECTED " in *" $t "*) ;; *) SELECTED="$SELECTED $t" ;; esac
  done
}

resolve_diff_base() {
  if [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ] && git -C "$ROOT" rev-parse --verify HEAD^2 >/dev/null 2>&1; then
    git -C "$ROOT" rev-parse HEAD^1
    return
  fi
  if [ -n "${READER_DIFF_BASE:-}" ] && git -C "$ROOT" rev-parse --verify "$READER_DIFF_BASE" >/dev/null 2>&1; then
    git -C "$ROOT" merge-base HEAD "$READER_DIFF_BASE" 2>/dev/null || printf '%s\n' "$READER_DIFF_BASE"
    return
  fi
  local best_ref="" best_ts=-1 ref ts
  for ref in origin/main github/main main; do
    if git -C "$ROOT" rev-parse --verify "$ref" >/dev/null 2>&1; then
      ts="$(git -C "$ROOT" log -1 --format=%ct "$ref" 2>/dev/null || echo 0)"
      if [ "$ts" -gt "$best_ts" ]; then
        best_ts="$ts"
        best_ref="$ref"
      fi
    fi
  done
  if [ -n "$best_ref" ]; then
    git -C "$ROOT" merge-base HEAD "$best_ref" 2>/dev/null || true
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
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    add lint
    case "$f" in
      testdata/*) add corpus apptest ;;
      Packages/ReaderTestSupport/*) add corpus ;;
      docs/sync-design/spec/fixtures/*) add core sync mobile spec ;;
      *.md) ;;
      Packages/ReaderCore/*) add core sync app ;;
      Packages/ReaderSync/*) add sync synce2e app ;;
      App/ReaderAppTests/*|Scripts/apptest.sh) add apptest ;;
      App/Reader/*|project.yml) add app apptest ;;
      Packages/ReaderKokoro/*|App/*|Scripts/check-release-driver.sh) add app ;;
      apps/mobile/src/sync/*|apps/mobile/scripts/fake-sync-server.ts|apps/mobile/scripts/synce2e-scenario.ts) add mobile synce2e ;;
      apps/mobile/*) add mobile ;;
      docs/sync-design/spec/*|docs/sync-design/tools/*) add spec synce2e ;;
      docs/sync-design/*) add spec ;;
      Scripts/gen-tokens.py|spec/*) add core sync mobile spec ;;
      Scripts/gen-contract.py) add sync mobile spec ;;
      Scripts/synce2e.sh) add synce2e ;;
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
}

pr_select() {
  local base files f non_doc=0 changed_count=0 has_spec_doc=0
  EXPLICIT=1
  PARALLEL=1
  base="$(resolve_diff_base)"
  if [ -z "$base" ]; then
    echo "pr: no diff base available; failing closed by selecting full suite"
    # shellcheck disable=SC2086
    add $FAST_CHECKS app apptest
    write_pr_plan "none" 0
    return
  fi

  files="$(list_changed_files "$base")"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    changed_count=$((changed_count + 1))
    case "$f" in
      docs/sync-design/spec/fixtures/*|testdata/*) non_doc=1 ;;
      docs/sync-design/*.md) has_spec_doc=1 ;;
      *.md) ;;
      *) non_doc=1 ;;
    esac
  done <<EOF
$files
EOF

  local short_base
  short_base="$(git -C "$ROOT" rev-parse --short "$base")"
  if [ "$changed_count" -gt 0 ] && [ "$non_doc" -eq 0 ]; then
    DOCS_ONLY=1
    add lint
    [ "$has_spec_doc" -eq 1 ] && add spec
    echo "pr: docs-only diff ($changed_count files vs $short_base); running lightweight checks:$SELECTED"
    write_pr_plan "$short_base" "$changed_count"
    return
  fi

  RUN_RELEASE_GUARD=0
  # shellcheck disable=SC2086
  add $FAST_CHECKS

  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      project.yml|App/Reader/E2E/*|App/Reader/AppDelegate.swift|App/Reader/main.swift|App/Reader/AppEnvironment.swift|App/Reader/TestFakes.swift|App/Reader/TestModeEnvironment.swift|App/Reader/SystemVoiceTTS.swift|App/Reader/Reader.entitlements|Scripts/check-release-driver.sh|Scripts/package-macos.sh|.github/workflows/release-main.yml)
        RUN_RELEASE_GUARD=1 ;;
    esac
    case "$f" in
      Packages/ReaderCore/Tests/*|Packages/ReaderSync/Tests/*) ;;
      testdata/*|Packages/ReaderCore/*|Packages/ReaderSync/*|App/ReaderAppTests/*|App/Reader/*|project.yml|Scripts/apptest.sh|Scripts/check.sh|Scripts/ci/*|.github/workflows/checks.yml)
        add app apptest ;;
      Packages/ReaderKokoro/*|App/*|Scripts/check-release-driver.sh)
        add app ;;
    esac
  done <<EOF
$files
EOF

  echo "pr: changes ($changed_count files vs $short_base) select:$SELECTED"
  write_pr_plan "$short_base" "$changed_count"
}

write_pr_plan() {
  local short_base="$1" changed_count="$2"
  local ci_fast_sel="" t run_app=false run_apptest=false
  for t in $FAST_CHECKS; do
    case " $SELECTED " in *" $t "*)
      # checks.yml runs Scripts/lint.sh in its own step before parallel fast checks.
      [ "$t" = "lint" ] || ci_fast_sel="${ci_fast_sel:+$ci_fast_sel }$t"
    ;; esac
  done
  case " $SELECTED " in *" app "*) run_app=true ;; esac
  case " $SELECTED " in *" apptest "*) run_apptest=true ;; esac

  # shellcheck disable=SC2086
  python3 - "$LOG_DIR/plan.json" "$short_base" "$changed_count" "$DOCS_ONLY" "$RUN_RELEASE_GUARD" $SELECTED <<'PY'
import json, pathlib, sys
out = pathlib.Path(sys.argv[1])
data = {"base": sys.argv[2], "changed_count": int(sys.argv[3]), "docs_only": sys.argv[4] == "1", "ci_release_guard": sys.argv[5] == "1" and "app" in sys.argv[6:], "selected": sys.argv[6:]}
out.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY

  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
      echo "fast_checks=$ci_fast_sel"
      echo "run_app=$run_app"
      echo "run_release_guard=$([ "$RUN_RELEASE_GUARD" = 1 ] && echo true || echo false)"
      echo "run_apptest=$run_apptest"
      echo "docs_only=$([ "$DOCS_ONLY" = 1 ] && echo true || echo false)"
    } >> "$GITHUB_OUTPUT"
  fi
}

record() {
  local name="$1" status="$2" msg="$3" secs="${4:-}" detail="${5:-}"
  RESULTS="$RESULTS$(printf '%-7s %-5s %s' "$name" "$status" "$msg")"$'\n'
  python3 - "$LOG_DIR/results.jsonl" "$name" "$status" "$secs" "$detail" <<'PY'
import json, sys
path, name, status, secs, detail = sys.argv[1:6]
row = {"name": name, "status": status, "seconds": int(secs) if secs.isdigit() else None, "detail": detail}
with open(path, "a", encoding="utf-8") as fh:
    fh.write(json.dumps(row) + "\n")
PY
}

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

excerpt() {
  local log="$1" name="${2:-}" lines
  lines=$(python3 "$ROOT/Scripts/ci/failure-lines.py" "$log" --root "$ROOT" --max 20 2>&1) || true
  printf '%s\n' "$lines"
  echo "   Reproduce: Scripts/check.sh $name (log: $log)"
  [ -n "$name" ] && printf '%s\n' "$lines" > "$LOG_DIR/$name.failures.txt"
  echo "   -- last lines:"
  tail -12 "$log" | sed "s#$ROOT/##g" | cut -c1-300
}

failure_detail() {
  local log="$1" status="$2" first
  first=$(python3 "$ROOT/Scripts/ci/failure-lines.py" "$log" --root "$ROOT" --detail 2>/dev/null) || first=""
  [ -n "$first" ] && printf 'exit %s: %s' "$status" "$first" || printf 'exit %s (see %s)' "$status" "$(basename "$log")"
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
    gh_group_end
    record "$name" FAIL "blocked by sandbox (log: $log)" "$secs" "blocked by sandbox"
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

check_lint() { "$ROOT/Scripts/lint.sh"; }
check_core() { FORMAL_CASES="${FORMAL_CASES:-200}" FORMAL_SEED="${FORMAL_SEED:-1337}" swift_test_pkg "$ROOT/Packages/ReaderCore" "ReaderCore"; }
check_sync() { FORMAL_CASES="${FORMAL_CASES:-200}" FORMAL_SEED="${FORMAL_SEED:-1337}" swift_test_pkg "$ROOT/Packages/ReaderSync" "ReaderSync"; }
check_corpus() { swift_test_pkg "$ROOT/Packages/ReaderTestSupport" "ReaderTestSupport"; }
check_spec() {
  python3 "$ROOT/Scripts/gen-tokens.py" --check && \
    python3 "$ROOT/Scripts/gen-contract.py" --check && \
    "$SPEC_PY" -I "$ROOT/docs/sync-design/tools/validate.py" "$ROOT/docs/sync-design/spec"
}
check_synce2e() { "$ROOT/Scripts/synce2e.sh"; }
check_apptest() { READER_CHECK_LOG_DIR="$LOG_DIR" "$ROOT/Scripts/apptest.sh"; }

check_mobile() {
  local m="$ROOT/apps/mobile"
  [ -d "$m/assets/vendor" ] || ( cd "$m" && node scripts/sync-vendor.mjs ) || return 1
  local cache_dir="${READER_MOBILE_CACHE_DIR:-$ROOT/build/mobile-cache}"
  mkdir -p "$cache_dir/jest" "$cache_dir/eslint"
  local tmp_dir p_tsc p_tsx p_jest p_lint st=0
  tmp_dir="$(mktemp -d "$TMP_ROOT/reader-mobile-check.XXXXXX")"
  ( cd "$m" && ./node_modules/.bin/tsc --noEmit --incremental --tsBuildInfoFile "$cache_dir/tsconfig.tsbuildinfo" && ./node_modules/.bin/tsc -p tsconfig.scripts.json --noEmit --incremental --tsBuildInfoFile "$cache_dir/tsconfig.scripts.tsbuildinfo" ) >"$tmp_dir/tsc.log" 2>&1 & p_tsc=$!
  ( cd "$m" && ./node_modules/.bin/tsx --test src/contract/*.test.ts src/highlight/*.test.ts src/formal/*.test.ts ) >"$tmp_dir/tsx.log" 2>&1 & p_tsx=$!
  ( cd "$m" && ./node_modules/.bin/jest --watchman=false --ci --maxWorkers=4 --testTimeout=15000 --cacheDirectory "$cache_dir/jest" ) >"$tmp_dir/jest.log" 2>&1 & p_jest=$!
  ( cd "$m" && ./node_modules/.bin/eslint . --cache --cache-location "$cache_dir/eslint/cache" ) >"$tmp_dir/lint.log" 2>&1 & p_lint=$!

  local pair name rest pid log rc
  for pair in "typecheck:$p_tsc:$tmp_dir/tsc.log" "tsx-tests:$p_tsx:$tmp_dir/tsx.log" "jest:$p_jest:$tmp_dir/jest.log" "lint:$p_lint:$tmp_dir/lint.log"; do
    name="${pair%%:*}"; rest="${pair#*:}"; pid="${rest%%:*}"; log="${rest#*:}"; rc=0
    wait "$pid" || rc=$?
    echo "==> [mobile] $name (exit $rc)"
    cat "$log"
    [ "$rc" -ne 0 ] && st=1
  done
  rm -rf "$tmp_dir"
  return "$st"
}

check_app() {
  local derived="${READER_BUILD_DIR:-$ROOT/build}"
  "$ROOT/Scripts/ci/ensure-xcodeproj.sh" || return 1
  local pkg_args=()
  if [ -n "${READER_SOURCE_PACKAGES_DIR:-}" ]; then
    pkg_args=(-clonedSourcePackagesDirPath "$READER_SOURCE_PACKAGES_DIR")
    if [ -d "$READER_SOURCE_PACKAGES_DIR/checkouts" ] && \
       [ -f "$ROOT/Reader.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" ]; then
      pkg_args+=(-onlyUsePackageVersionsFromResolvedFile)
    fi
  fi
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
    echo "app: skipping Release build on PR (release-main.yml enforces before release)"
    return 0
  fi
  xcodebuild -project "$ROOT/Reader.xcodeproj" -scheme Reader -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" \
    ${pkg_args[@]+"${pkg_args[@]}"} \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- build || return 1
  "$ROOT/Scripts/check-release-driver.sh" "$derived/Build/Products/Release/Reader.app"
}

check_prereqs() {
  case "$1" in
    lint) command -v python3 >/dev/null || { echo "python3 not found"; return 1; } ;;
    core|sync|corpus) command -v swift >/dev/null || { echo "swift not found"; return 1; } ;;
    mobile)
      command -v npm >/dev/null || { echo "npm not found"; return 1; }
      [ -d "$ROOT/apps/mobile/node_modules" ] || { echo "run: npm ci --prefix apps/mobile"; return 1; } ;;
    spec)
      "$SPEC_PY" -c 'import jsonschema, referencing' 2>/dev/null || {
        echo "needs jsonschema referencing (pip install, or set READER_SPEC_PYTHON)"; return 1; } ;;
    synce2e)
      command -v swift >/dev/null || { echo "swift not found"; return 1; }
      command -v npm >/dev/null || { echo "npm not found"; return 1; }
      [ -d "$ROOT/apps/mobile/node_modules" ] || { echo "run: npm ci --prefix apps/mobile"; return 1; } ;;
    app|apptest)
      command -v xcodegen >/dev/null || { echo "run: brew install xcodegen"; return 1; }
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
  case " $targets " in *" mobile "*) export READER_SYNCE2E_SKIP_TYPECHECK=1 ;; esac
  for t in $targets; do
    if ! why="$(check_prereqs "$t")"; then
      missing "$t" "$why"
      continue
    fi
    while [ "$running" -ge "$max_jobs" ]; do
      local next_pids="" p alive=0
      for p in $pids; do
        if kill -0 "$p" 2>/dev/null; then
          next_pids="$next_pids $p"; alive=$((alive + 1))
        else
          wait "$p" || true
        fi
      done
      pids="$next_pids"; running=$alive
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
  for pid in $pids; do wait "$pid" || true; done
  for t in $ran; do
    local log="$LOG_DIR/$t.log" meta="$LOG_DIR/.meta.$t" st=1 secs=0
    if [ -f "$meta" ]; then read -r st secs < "$meta" || true; rm -f "$meta"; fi
    if [ "$st" -eq 0 ]; then
      echo "    $t: PASS (${secs}s)"
      record "$t" PASS "${secs}s" "$secs" ""
    else
      FAILED=$((FAILED + 1))
      gh_group_start "FAIL: $t (${secs}s)"
      if blocked_by_sandbox "$log"; then
        echo "-- $t blocked by sandbox (see $log)."
        record "$t" FAIL "blocked by sandbox (log: $log)" "$secs" "blocked by sandbox"
      else
        echo "-- $t failed (exit $st). Error lines, then the end of $log:"
        excerpt "$log" "$t"
        record "$t" FAIL "${secs}s, log: $log" "$secs" "$(failure_detail "$log" "$st")"
      fi
      gh_group_end
    fi
  done
}

[ $# -eq 0 ] && set -- auto
while [ $# -gt 0 ]; do
  arg="$1"
  case "$arg" in
    -h|--help|help) usage; exit 0 ;;
    --parallel) PARALLEL=1 ;;
    --plan-pr) PLAN_ONLY=1; pr_select ;;
    auto) auto_select ;;
    pr)
      pr_select
      # ./reader follows the same Release selection as checks.yml. Keep
      # standalone check.sh pr, app and all at their full local defaults.
      if [ "${READER_PR_MATCH_CI:-0}" = 1 ] && [ "$RUN_RELEASE_GUARD" = 0 ]; then
        export READER_SKIP_RELEASE_CHECK=1
      fi ;;
    all)
      PARALLEL=1
      # shellcheck disable=SC2086
      add $FAST_CHECKS app apptest ;;
    lint|core|sync|mobile|spec|corpus|synce2e|app|apptest)
      EXPLICIT=1; add "$arg" ;;
    *) echo "unknown check: $arg" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

[ "$PLAN_ONLY" = 1 ] && exit 0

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

if [[ " $SELECTED " == *" app "* && " $SELECTED " == *" apptest "* ]]; then
  export READER_APP_BUILD_FOR_TESTING=1
fi
for t in $GUI_CHECKS; do
  case " $SELECTED " in *" $t "*) ;; *) continue ;; esac
  before=$((FAILED + SKIPPED))
  run_target "$t"
  if [ "$t" = app ] && [ "${READER_APP_BUILD_FOR_TESTING:-0}" = 1 ]; then
    # Never test stale products when this invocation failed to build them.
    [ $((FAILED + SKIPPED)) -eq "$before" ] || break
    export READER_APPTEST_SKIP_BUILD=1
  fi
done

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
