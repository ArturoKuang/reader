#!/bin/bash
# perf.sh: manage core benchmarks, real app timings, baselines, trend reports, and xctrace diagnosis (spec §7.8).
#
# Usage:
#   Scripts/perf.sh --app [--tier S|L] [--full] [--no-compare] [--baseline <path>] [--log-dir <dir>]
#       Run perf-tagged E2E flows (10 repetitions), evaluate against same-machine baseline (+20% & +50 ms),
#       rerun any failing case once, record history, and capture xctrace Time Profiler on confirmed failure.
#   Scripts/perf.sh --update-baseline [--core | --app] [--tier S|L] [--full] [--include-300mb] [--only <filter>]
#       Record real baselines on this machine into perf/baselines/<machine-key>.json.
#       This is the ONLY command that writes baseline files.
#   Scripts/perf.sh --diagnose <case-id> [--book <book-id>] [--out <dir>] [--time-limit 15s]
#       Run one isolated app launch under xctrace Time Profiler and save time-profiler.trace.
#   Scripts/perf.sh --report [--limit N] [--machine-key <key>] [--history <path>]
#       Print readable trend summaries for both core benchmarks and app timings from history JSONL.
#   Scripts/perf.sh --machine-key
#       Print the deterministic machine key for this host.
#   Scripts/perf.sh [--all] [--tier L|S] [--include-300mb]
#       Run core benchmarks against the machine's baseline.
#
# Works with macOS bash 3.2.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORPUS_DIR="${READER_CORPUS_DIR:-$ROOT/build/corpus}"
BENCH_PKG="$ROOT/Packages/ReaderBench"
E2E_PKG="$ROOT/Packages/ReaderE2E"
if [ -n "${READER_SWIFTPM_CACHE:-}" ]; then
  BENCH_SCRATCH="$READER_SWIFTPM_CACHE/ReaderBench-release"
  BENCH_DEBUG_SCRATCH="$READER_SWIFTPM_CACHE/ReaderBench-test"
  E2E_SCRATCH="$READER_SWIFTPM_CACHE/ReaderE2E"
else
  BENCH_SCRATCH="$ROOT/build/bench-build"
  BENCH_DEBUG_SCRATCH="$ROOT/build/bench-debug-build"
  E2E_SCRATCH="$ROOT/build/e2e-build"
fi
TMP_ROOT="${TMPDIR:-/tmp}"
TMP_ROOT="${TMP_ROOT%/}"
LOG_DIR="${READER_CHECK_LOG_DIR:-$TMP_ROOT/reader-check}"

MODE="run"
SCOPE="default"   # default | core | app | both
TIER=""
FULL_MODE=0
INCLUDE_300MB=0
EXPLICIT_SCOPE=0
NO_COMPARE=0
BASELINE_OVERRIDE=""
HISTORY_OVERRIDE=""
APP_PATH_OVERRIDE="${READER_E2E_APP:-}"
DIAG_CASE=""
DIAG_BOOK=""
DIAG_OUT=""
DIAG_TIME_LIMIT="15s"
PASS_ARGS=()

i=1
while [ $i -le $# ]; do
  arg="${!i}"
  case "$arg" in
    -h|--help)
      sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --app)
      if [ "$SCOPE" = "core" ]; then
        SCOPE="both"
      else
        SCOPE="app"
      fi
      ;;
    --core)
      if [ "$SCOPE" = "app" ]; then
        SCOPE="both"
      else
        SCOPE="core"
      fi
      ;;
    --update-baseline)
      MODE="update-baseline"
      ;;
    --report)
      MODE="report"
      ;;
    --diagnose)
      MODE="diagnose"
      i=$((i + 1))
      DIAG_CASE="${!i:-}"
      ;;
    --book)
      i=$((i + 1))
      DIAG_BOOK="${!i:-}"
      ;;
    --out)
      i=$((i + 1))
      DIAG_OUT="${!i:-}"
      ;;
    --time-limit)
      i=$((i + 1))
      DIAG_TIME_LIMIT="${!i:-15s}"
      ;;
    --app-path)
      i=$((i + 1))
      APP_PATH_OVERRIDE="${!i:-}"
      ;;
    --log-dir)
      i=$((i + 1))
      LOG_DIR="${!i:-$LOG_DIR}"
      PASS_ARGS+=(--log-dir "$LOG_DIR")
      ;;
    --baseline)
      i=$((i + 1))
      BASELINE_OVERRIDE="${!i:-}"
      PASS_ARGS+=(--baseline "$BASELINE_OVERRIDE")
      ;;
    --history)
      i=$((i + 1))
      HISTORY_OVERRIDE="${!i:-}"
      PASS_ARGS+=(--history "$HISTORY_OVERRIDE")
      ;;
    --no-compare)
      NO_COMPARE=1
      PASS_ARGS+=(--no-compare)
      ;;
    --machine-key)
      if [ "$MODE" = "report" ]; then
        i=$((i + 1))
        PASS_ARGS+=(--machine-key "${!i:-}")
      else
        MODE="machine-key"
      fi
      ;;
    --tier)
      i=$((i + 1))
      TIER="${!i:-}"
      PASS_ARGS+=(--tier "$TIER")
      ;;
    --include-300mb)
      INCLUDE_300MB=1
      PASS_ARGS+=(--include-300mb)
      ;;
    --full)
      FULL_MODE=1
      EXPLICIT_SCOPE=1
      PASS_ARGS+=(--full)
      ;;
    --all|--only)
      EXPLICIT_SCOPE=1
      PASS_ARGS+=("$arg")
      if [ "$arg" = "--only" ]; then
        i=$((i + 1))
        PASS_ARGS+=("${!i:-}")
      fi
      ;;
    *)
      PASS_ARGS+=("$arg")
      ;;
  esac
  i=$((i + 1))
done

is_bin_fresh() {
  local bin="$1"; shift
  [ -x "$bin" ] || return 1
  local stale
  stale="$(find "$@" -maxdepth 4 \( -name '*.swift' -o -name 'Package.swift' -o -name 'Package.resolved' \) -newer "$bin" -print -quit 2>/dev/null || true)"
  [ -z "$stale" ]
}

build_bench_bin() {
  local config="${1:-release}"
  if [ "$config" = "debug" ]; then
    if [ -n "${BUILT_BENCH_DEBUG_BIN:-}" ] && [ -x "$BUILT_BENCH_DEBUG_BIN" ]; then
      printf '%s\n' "$BUILT_BENCH_DEBUG_BIN"
      return 0
    fi
    if is_bin_fresh "$BENCH_DEBUG_SCRATCH/debug/reader-bench" "$BENCH_PKG/Sources" "$BENCH_PKG/Package.swift" "$ROOT/Packages/ReaderCore/Sources" "$ROOT/Packages/ReaderSync/Sources" "$ROOT/Packages/ReaderTestSupport/Sources"; then
      printf '%s\n' "$BENCH_DEBUG_SCRATCH/debug/reader-bench"
      return 0
    fi
    swift build --package-path "$BENCH_PKG" --scratch-path "$BENCH_DEBUG_SCRATCH" -c debug --product reader-bench >/dev/null
    if [ -x "$BENCH_DEBUG_SCRATCH/debug/reader-bench" ]; then
      printf '%s\n' "$BENCH_DEBUG_SCRATCH/debug/reader-bench"
      return 0
    fi
    local bin_dir
    bin_dir="$(swift build --package-path "$BENCH_PKG" --scratch-path "$BENCH_DEBUG_SCRATCH" -c debug --show-bin-path)"
    printf '%s\n' "$bin_dir/reader-bench"
    return 0
  fi
  if [ -n "${BUILT_BENCH_BIN:-}" ] && [ -x "$BUILT_BENCH_BIN" ]; then
    printf '%s\n' "$BUILT_BENCH_BIN"
    return 0
  fi
  if is_bin_fresh "$BENCH_SCRATCH/release/reader-bench" "$BENCH_PKG/Sources" "$BENCH_PKG/Package.swift" "$ROOT/Packages/ReaderCore/Sources" "$ROOT/Packages/ReaderSync/Sources" "$ROOT/Packages/ReaderTestSupport/Sources"; then
    printf '%s\n' "$BENCH_SCRATCH/release/reader-bench"
    return 0
  fi
  swift build --package-path "$BENCH_PKG" --scratch-path "$BENCH_SCRATCH" -c release --product reader-bench >/dev/null
  if [ -x "$BENCH_SCRATCH/release/reader-bench" ]; then
    printf '%s\n' "$BENCH_SCRATCH/release/reader-bench"
    return 0
  fi
  local bin_dir
  bin_dir="$(swift build --package-path "$BENCH_PKG" --scratch-path "$BENCH_SCRATCH" -c release --show-bin-path)"
  printf '%s\n' "$bin_dir/reader-bench"
}

build_flow_bin() {
  if [ -n "${BUILT_FLOW_BIN:-}" ] && [ -x "$BUILT_FLOW_BIN" ]; then
    printf '%s\n' "$BUILT_FLOW_BIN"
    return 0
  fi
  if is_bin_fresh "$E2E_SCRATCH/debug/reader-flow" "$E2E_PKG/Sources" "$E2E_PKG/Package.swift" "$ROOT/Packages/ReaderCore/Sources" "$ROOT/Packages/ReaderTestSupport/Sources"; then
    printf '%s\n' "$E2E_SCRATCH/debug/reader-flow"
    return 0
  fi
  swift build --package-path "$E2E_PKG" --scratch-path "$E2E_SCRATCH" -c debug --product reader-flow >/dev/null
  if [ -x "$E2E_SCRATCH/debug/reader-flow" ]; then
    printf '%s\n' "$E2E_SCRATCH/debug/reader-flow"
    return 0
  fi
  local bin_dir
  bin_dir="$(swift build --package-path "$E2E_PKG" --scratch-path "$E2E_SCRATCH" -c debug --show-bin-path)"
  printf '%s\n' "$bin_dir/reader-flow"
}

ensure_debug_app() {
  if [ -n "$APP_PATH_OVERRIDE" ]; then
    if [ ! -x "$APP_PATH_OVERRIDE/Contents/MacOS/Reader" ]; then
      echo "error: Reader.app executable missing at $APP_PATH_OVERRIDE" >&2
      return 1
    fi
    printf '%s\n' "$APP_PATH_OVERRIDE"
    return 0
  fi
  local derived="${READER_BUILD_DIR:-$ROOT/build}"
  local pkg_args=()
  if [ -n "${READER_SOURCE_PACKAGES_DIR:-}" ]; then
    pkg_args=(-clonedSourcePackagesDirPath "$READER_SOURCE_PACKAGES_DIR")
  fi
  "$ROOT/Scripts/ci/ensure-xcodeproj.sh"
  xcodebuild \
    -project "$ROOT/Reader.xcodeproj" \
    -scheme Reader \
    -configuration Debug \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$derived" \
    ${pkg_args[@]+"${pkg_args[@]}"} \
    CODE_SIGN_IDENTITY=- \
    build >/dev/null
  local built="$derived/Build/Products/Debug/Reader.app"
  if [ ! -x "$built/Contents/MacOS/Reader" ]; then
    echo "error: built Debug Reader.app missing at $built" >&2
    return 1
  fi
  printf '%s\n' "$built"
}

ensure_corpus_tier() {
  local want_tier="$1"
  if [ "$want_tier" = "L" ]; then
    if [ "$INCLUDE_300MB" = 1 ]; then
      READER_CORPUS_DIR="$CORPUS_DIR" "$ROOT/Scripts/make-corpus.swift" --tier L --include-300mb >/dev/null
    else
      READER_CORPUS_DIR="$CORPUS_DIR" "$ROOT/Scripts/make-corpus.swift" --tier L >/dev/null
    fi
  fi
}

resolve_corpus_book_path() {
  local book_id="$1"
  python3 - "$ROOT/testdata/corpus/manifest.json" "$ROOT/testdata/corpus" "$CORPUS_DIR" "$book_id" <<'PY'
import json
import os
import sys

manifest_path, corpus_root, generated_root, target_id = sys.argv[1:5]
with open(manifest_path, encoding="utf-8") as fh:
    data = json.load(fh)
books = data.get("books", [])
chosen = None
if target_id:
    for item in books:
        if item.get("id") == target_id:
            chosen = item
            break
if chosen is None:
    for item in books:
        if item.get("id") == "pdf-text-10p":
            chosen = item
            break
if chosen is None and books:
    chosen = books[0]
if chosen is None:
    sys.exit(1)
rel = chosen["file"]
direct = os.path.join(corpus_root, rel)
if os.path.exists(direct):
    print(direct)
elif rel.startswith("generated/"):
    print(os.path.join(generated_root, rel))
else:
    print(direct)
PY
}

# Isolated xctrace Time Profiler capture for a single failing case (spec §7.8).
diagnose_case_with_xctrace() {
  local case_id="$1"
  local book_id="${2:-pdf-text-10p}"
  local out_dir="$3"
  local app_bundle="$4"
  local time_limit="${5:-15s}"

  if ! command -v xcrun >/dev/null || ! xcrun xctrace version >/dev/null 2>&1; then
    echo "warning: xctrace not available; skipping Time Profiler capture for $case_id" >&2
    return 0
  fi

  local book_src
  book_src="$(resolve_corpus_book_path "$book_id" || true)"
  if [ -z "$book_src" ] || [ ! -e "$book_src" ]; then
    echo "warning: could not locate corpus book '$book_id' for xctrace diagnosis" >&2
    return 0
  fi

  mkdir -p "$out_dir"
  local trace_out="$out_dir/time-profiler.trace"
  rm -rf "$trace_out"

  # Run inside a subshell sourcing Scripts/lib/isolate.sh so the traced app is 100% isolated.
  (
    # shellcheck source=Scripts/lib/isolate.sh
    . "$ROOT/Scripts/lib/isolate.sh"
    # Avoid "xctrace" in the scratch path: macOS _RegisterApplication rejects paths containing it.
    reader_iso_init "diag"
    trap 'reader_iso_finish $?' EXIT
    reader_iso_copy_books "$book_src"
    local copied_book
    copied_book="$READER_ISO_BOOKS/$(basename "$book_src")"
    local diag_socket="$READER_ISO_SCRATCH/e2e.sock"
    local diag_metrics="$READER_ISO_SCRATCH/xctrace-metrics.jsonl"
    rm -f "$diag_socket" "$diag_metrics" "$out_dir/xctrace-metrics.jsonl"

    # Launch Reader inside our isolated Aqua GUI session via reader_iso_launch (avoids Spotlight
    # bundle-name ambiguity and DTServiceHub bootstrap failures under non-TTY CI logs).
    export READER_TEST_MODE=1
    export READER_E2E_SOCKET="$diag_socket"
    export READER_TEST_METRICS="$diag_metrics"
    reader_iso_launch "$app_bundle"

    local waited=0
    while [ ! -S "$diag_socket" ] && [ $waited -lt 100 ]; do
      sleep 0.05
      waited=$((waited + 1))
    done
    if [ ! -S "$diag_socket" ]; then
      echo "  [DIAGNOSE] warning: E2E socket did not appear for xctrace target" >&2
      return 0
    fi

    echo "  [DIAGNOSE] Recording xctrace Time Profiler ($time_limit) for $case_id (PID $READER_ISO_PID) -> $trace_out"
    : >"$out_dir/xctrace.log"
    xcrun xctrace record \
      --template 'Time Profiler' \
      --no-prompt \
      --time-limit "$time_limit" \
      --output "$trace_out" \
      --attach "$READER_ISO_PID" \
      >"$out_dir/xctrace.log" 2>&1 &
    local xctrace_pid=$!

    # Wait until xctrace reports recording has started (up to 5 s) before driving openBook.
    local rec_wait=0
    while [ $rec_wait -lt 100 ]; do
      if grep -q "Starting recording" "$out_dir/xctrace.log" 2>/dev/null; then
        break
      fi
      if ! kill -0 "$xctrace_pid" 2>/dev/null; then
        break
      fi
      sleep 0.05
      rec_wait=$((rec_wait + 1))
    done

    # Drive openBook -> pageFirstDrawn + bookTextReady -> quit while Time Profiler is recording.
    python3 - "$diag_socket" "$copied_book" <<'PY' >/dev/null 2>&1 || true
import json
import socket
import sys
import time

sock_path, book_path = sys.argv[1], sys.argv[2]

def send(cmd, params):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(8.0)
    s.connect(sock_path)
    req = json.dumps({"id": cmd, "command": cmd, "params": params}) + "\n"
    s.sendall(req.encode("utf-8"))
    buf = b""
    while b"\n" not in buf:
        chunk = s.recv(4096)
        if not chunk:
            break
        buf += chunk
    s.close()
    return json.loads(buf.decode("utf-8")) if buf else {}

send("openBook", {"path": book_path})
wait_until = time.time() + 10.0
seen = set()
while time.time() < wait_until:
    res = send("signals", {"since": 0})
    for ev in res.get("result", {}).get("signals", []):
        seen.add(ev.get("name"))
    if "reader.page.firstDrawn" in seen and "reader.bookText.ready" in seen:
        break
    time.sleep(0.05)
send("quit", {})
PY

    wait "$xctrace_pid" 2>/dev/null || true
    if [ -f "$diag_metrics" ]; then
      cp "$diag_metrics" "$out_dir/xctrace-metrics.jsonl"
    fi
    if [ -f "$READER_ISO_LOG" ]; then
      cp "$READER_ISO_LOG" "$out_dir/app.log"
    fi
  )

  if [ -d "$trace_out" ]; then
    echo "  [DIAGNOSE] Saved trace bundle: $trace_out"
  else
    echo "  [DIAGNOSE] warning: xctrace did not produce $trace_out (see $out_dir/xctrace.log)" >&2
  fi
}

# Noise control (spec §7.8): wait briefly for the host CPU to settle before measuring timings.
wait_for_idle_machine() {
  local max_wait="${READER_PERF_IDLE_WAIT_SEC:-60}"
  local min_idle="${READER_PERF_MIN_IDLE_PCT:-65}"
  if [ "$max_wait" -le 0 ] 2>/dev/null || ! command -v iostat >/dev/null 2>&1; then
    return 0
  fi
  local waited=0 idle=100 load1="0.00"
  while true; do
    local sample
    sample="$(iostat -n 0 -c 2 -w 1 2>/dev/null | tail -n 1 || true)"
    idle="$(printf '%s\n' "$sample" | awk '{print $3}')"
    load1="$(printf '%s\n' "$sample" | awk '{print $4}')"
    case "$idle" in
      ''|*[!0-9]*) idle=100 ;;
    esac
    if [ "$idle" -ge "$min_idle" ]; then
      echo "==> [PERF] Host idle check OK (cpu_idle=${idle}%, load_1m=${load1})"
      return 0
    fi
    if [ "$waited" -ge "$max_wait" ]; then
      echo "==> [PERF] Host CPU still busy (cpu_idle=${idle}%, load_1m=${load1}) after ${waited}s; proceeding"
      return 0
    fi
    if [ "$waited" -eq 0 ]; then
      echo "==> [PERF] Waiting for idle host (cpu_idle=${idle}%, load_1m=${load1}, need >=${min_idle}%)..."
    fi
    sleep 2
    waited=$((waited + 3))
  done
}

run_app_perf() {
  local update_mode="$1" # 0 or 1
  local app_tier="${TIER:-S}"
  if [ "$FULL_MODE" = 1 ]; then
    app_tier="L"
  fi
  ensure_corpus_tier "$app_tier"

  local bench_bin flow_bin app_bundle
  # evaluate-app only parses JSONL and computes p50/p90; Debug reader-bench avoids a ~40s Release
  # rebuild of ReaderCore on app-perf-only PRs while producing identical statistics.
  bench_bin="$(build_bench_bin debug)"
  BUILT_BENCH_DEBUG_BIN="$bench_bin"
  flow_bin="$(build_flow_bin)"
  app_bundle="$(ensure_debug_app)"

  local include_tag="pr"
  if [ "$FULL_MODE" = 1 ] || [ "$app_tier" = "L" ]; then
    include_tag="perf"
  fi

  local work_dir
  work_dir="$(mktemp -d "$TMP_ROOT/reader-perf-app.XXXXXX")"
  trap 'rm -rf "${work_dir:-}"' EXIT

  local samples_pass1="$work_dir/samples-pass1.jsonl"
  local samples_rerun="$work_dir/samples-rerun.jsonl"
  local eval_json1="$work_dir/eval-pass1.json"
  local eval_json2="$work_dir/eval-pass2.json"
  local flows_dir="$ROOT/Tests/E2E/flows/perf"

  wait_for_idle_machine
  echo "==> Running app performance flows (tier=$app_tier, tag=$include_tag)"
  READER_CORPUS_DIR="$CORPUS_DIR" "$flow_bin" test "$flows_dir" \
    --include-tags "$include_tag" \
    --no-leaks \
    --app "$app_bundle" \
    --manifest "$ROOT/testdata/corpus/manifest.json" \
    --log-dir "$LOG_DIR" \
    --metrics-output "$samples_pass1"

  local eval_args=(evaluate-app --samples "$samples_pass1" --tier "$app_tier" --repo "$ROOT" --log-dir "$LOG_DIR")
  if [ -n "$BASELINE_OVERRIDE" ]; then
    eval_args+=(--baseline "$BASELINE_OVERRIDE")
  fi
  if [ -n "$HISTORY_OVERRIDE" ]; then
    eval_args+=(--history "$HISTORY_OVERRIDE")
  fi
  if [ "$NO_COMPARE" = 1 ]; then
    eval_args+=(--no-compare)
  fi

  if [ "$update_mode" = 1 ]; then
    "$bench_bin" "${eval_args[@]}" --update-baseline
    return 0
  fi

  # Pass 1 comparison (no history write yet, JSON to inspect failures for targeted single rerun).
  local pass1_status=0
  "$bench_bin" "${eval_args[@]}" --no-history --json >"$eval_json1" || pass1_status=$?

  if [ "$pass1_status" -eq 0 ]; then
    "$bench_bin" "${eval_args[@]}"
    return 0
  fi

  # Automatic single rerun of ONLY failing flow/book case(s) (spec §7.8 noise control).
  echo "==> [RERUN] App timing(s) crossed threshold on pass 1; rerunning failing case(s) once..."
  wait_for_idle_machine
  local rerun_targets
  rerun_targets="$(python3 - "$eval_json1" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
raw = []
for item in data.get("failedCases", []):
    flow = item.get("flow") or ""
    book = item.get("bookId") or ""
    if not flow:
        interval = item.get("interval") or ""
        flow = "perf-open-cold" if interval in ("launch", "open.cold") else "perf-open-warm"
    raw.append((flow, book))
# If an entire flow (book == "") is already scheduled (e.g. app.launch), skip redundant per-book entries for it.
whole_flows = {flow for flow, book in raw if not book}
seen = set()
for flow, book in raw:
    if book and flow in whole_flows:
        continue
    key = (flow, book)
    if key not in seen:
        seen.add(key)
        print(f"{flow}\t{book}")
PY
)"

  : >"$samples_rerun"
  local rerun_idx=0
  while IFS=$'\t' read -r flow_slug book_id; do
    [ -n "$flow_slug" ] || continue
    local flow_file="$flows_dir/${flow_slug}.yaml"
    if [ ! -f "$flow_file" ]; then
      flow_file="$flows_dir"
    fi
    rerun_idx=$((rerun_idx + 1))
    local part_out="$work_dir/samples-rerun-${rerun_idx}.jsonl"
    local flow_args=(test "$flow_file" --no-leaks --app "$app_bundle" --manifest "$ROOT/testdata/corpus/manifest.json" --log-dir "$LOG_DIR" --metrics-output "$part_out")
    if [ -n "$book_id" ]; then
      flow_args+=(--books "id:$book_id")
    else
      flow_args+=(--include-tags "$include_tag")
    fi
    READER_CORPUS_DIR="$CORPUS_DIR" "$flow_bin" "${flow_args[@]}"
    cat "$part_out" >>"$samples_rerun"
  done <<EOF
$rerun_targets
EOF

  # Final evaluation with pass 1 + rerun samples, writing spec §8 failure reports & history.
  local pass2_status=0
  "$bench_bin" "${eval_args[@]}" --rerun-samples "$samples_rerun" --write-reports --no-history --json >"$eval_json2" || pass2_status=$?
  "$bench_bin" "${eval_args[@]}" --rerun-samples "$samples_rerun" --write-reports || true

  if [ "$pass2_status" -eq 0 ]; then
    return 0
  fi

  # Confirmed twice-failing app timings -> run xctrace Time Profiler on each failing case (spec §7.8).
  local confirmed_cases
  confirmed_cases="$(python3 - "$eval_json2" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
for item in data.get("failedCases", []):
    cid = item.get("id") or "app-perf"
    book = item.get("bookId") or "pdf-text-10p"
    print(f"{cid}\t{book}")
PY
)"

  while IFS=$'\t' read -r case_id book_id; do
    [ -n "$case_id" ] || continue
    local safe_id="${case_id//\//_}"
    diagnose_case_with_xctrace "$case_id" "$book_id" "$LOG_DIR/perf/$safe_id" "$app_bundle" "$DIAG_TIME_LIMIT"
  done <<EOF
$confirmed_cases
EOF

  return 1
}

case "$MODE" in
  machine-key)
    BIN="$(build_bench_bin debug)"
    exec "$BIN" machine-key
    ;;
  report)
    BIN="$(build_bench_bin debug)"
    exec "$BIN" report --repo "$ROOT" ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
    ;;
  diagnose)
    if [ -z "$DIAG_CASE" ]; then
      echo "error: --diagnose requires <case-id>" >&2
      exit 2
    fi
    APP_BUNDLE="$(ensure_debug_app)"
    OUT_DIR="${DIAG_OUT:-$LOG_DIR/perf/${DIAG_CASE//\//_}}"
    diagnose_case_with_xctrace "$DIAG_CASE" "${DIAG_BOOK:-pdf-text-10p}" "$OUT_DIR" "$APP_BUNDLE" "$DIAG_TIME_LIMIT"
    ;;
  update-baseline)
    CORE_TIER="${TIER:-L}"
    if [ "$SCOPE" = "default" ] || [ "$SCOPE" = "both" ] || [ "$SCOPE" = "core" ]; then
      BIN="$(build_bench_bin release)"
      BUILT_BENCH_BIN="$BIN"
      ensure_corpus_tier "$CORE_TIER"
      CORE_ARGS=(update-baseline --repo "$ROOT" --corpus-dir "$CORPUS_DIR" --tier "$CORE_TIER")
      if [ "$EXPLICIT_SCOPE" = 0 ]; then
        CORE_ARGS+=(--all)
      fi
      "$BIN" "${CORE_ARGS[@]}" ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
    fi
    if [ "$SCOPE" = "default" ] || [ "$SCOPE" = "both" ] || [ "$SCOPE" = "app" ]; then
      run_app_perf 1
    fi
    ;;
  run)
    if [ "$SCOPE" = "app" ]; then
      run_app_perf 0
    elif [ "$SCOPE" = "both" ]; then
      if [ "$EXPLICIT_SCOPE" = 0 ]; then
        PASS_ARGS+=(--all)
      fi
      "$ROOT/Scripts/bench.sh" ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
      run_app_perf 0
    else
      if [ "$EXPLICIT_SCOPE" = 0 ]; then
        PASS_ARGS+=(--all)
      fi
      exec "$ROOT/Scripts/bench.sh" ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
    fi
    ;;
esac
