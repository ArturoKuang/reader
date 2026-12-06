#!/usr/bin/env bash
# Unified Outer Formal Verification Harness for Reader (G0 -> G1 -> G2 -> G3).
# Runs:
#   G0: Pinned tla2tools.jar SHA-256 verification + static analysis + code-quality ratchet
#   G1: Exhaustive TLA+/TLC model checking + mandatory negative canary kill proofs
#   G2: Swift ReaderCore & ReaderSync property/stateful harnesses + mobile TS formal harness
#   G3: Anti-cheat guard + spec-to-code sync_commit drift check
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

MODE="standard"
SINGLE_MODEL=""
ONLY_STAGE=""
SKIP_CODE=0
SKIP_STATIC=0
REPORT_DIR="${FORMAL_REPORT_DIR:-$ROOT/.formal-reports}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE="$2"
      shift 2
      ;;
    --model)
      SINGLE_MODEL="$2"
      shift 2
      ;;
    --stage)
      ONLY_STAGE="$2"
      shift 2
      ;;
    --skip-code)
      SKIP_CODE=1
      shift
      ;;
    --skip-static)
      SKIP_STATIC=1
      shift
      ;;
    --report-dir)
      REPORT_DIR="$2"
      shift 2
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./Scripts/formal-verify.sh [--mode standard|deep] [--model <Name>] [--stage g0|g1|g2|g3] [--skip-code] [--skip-static] [--report-dir DIR]
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ "$MODE" != "standard" && "$MODE" != "deep" ]]; then
  echo "Invalid --mode: $MODE (expected standard or deep)" >&2
  exit 2
fi
if [[ -n "$ONLY_STAGE" && "$ONLY_STAGE" != "g0" && "$ONLY_STAGE" != "g1" && "$ONLY_STAGE" != "g2" && "$ONLY_STAGE" != "g3" ]]; then
  echo "Invalid --stage: $ONLY_STAGE (expected g0, g1, g2, or g3)" >&2
  exit 2
fi

want_stage() {
  [[ -z "$ONLY_STAGE" || "$ONLY_STAGE" == "$1" ]]
}

mkdir -p "$REPORT_DIR"

resolve_java() {
  if [[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/java" ]]; then
    echo "$JAVA_HOME/bin/java"
  elif [[ -x "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home/bin/java" ]]; then
    echo "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home/bin/java"
  elif [[ -x "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home/bin/java" ]]; then
    echo "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home/bin/java"
  elif command -v java >/dev/null 2>&1; then
    command -v java
  else
    echo ""
  fi
}

JAVA_BIN="$(resolve_java)"
TLA_JAR="${TLA2TOOLS_JAR:-$HOME/ci/tools/tla2tools.jar}"
if [[ "$MODE" == "deep" ]]; then
  TLC_WORKERS="${TLC_WORKERS:-6}"
  TLC_XMX="${TLC_XMX:-8g}"
else
  TLC_WORKERS="${TLC_WORKERS:-4}"
  TLC_XMX="${TLC_XMX:-4g}"
fi

SSD_ROOT="${CI_SSD_ROOT:-/Volumes/T9/ci}"
if [[ -n "${TLC_META_ROOT:-}" ]]; then
  META_BASE="$TLC_META_ROOT"
elif [[ -d "$SSD_ROOT/tlc" && -w "$SSD_ROOT/tlc" ]]; then
  META_BASE="$SSD_ROOT/tlc"
else
  META_BASE="${RUNNER_TEMP:-/tmp}"
fi
mkdir -p "$META_BASE"

if [[ -z "$JAVA_BIN" ]]; then
  echo "FAIL: Java runtime not found. Set JAVA_HOME or install openjdk@17." >&2
  exit 1
fi
if [[ ! -f "$TLA_JAR" ]]; then
  echo "FAIL: tla2tools.jar not found at $TLA_JAR. Set TLA2TOOLS_JAR." >&2
  exit 1
fi

EXPECTED_SHA="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["tla2tools_sha256"])' "$ROOT/formal/manifest.json")"
ACTUAL_SHA="$(shasum -a 256 "$TLA_JAR" | awk '{print $1}')"
if [[ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]]; then
  echo "FAIL: tla2tools.jar SHA-256 mismatch! expected=$EXPECTED_SHA actual=$ACTUAL_SHA ($TLA_JAR)" >&2
  exit 1
fi
echo "==> Toolchain verified: $TLA_JAR (sha256=${ACTUAL_SHA:0:12}...) with $JAVA_BIN"

SCRATCH_META="$(mktemp -d "${META_BASE%/}/tlc-reader-XXXXXX")"
G0_LOG=""
cleanup() {
  rm -rf "$SCRATCH_META"
  [[ -n "${G0_LOG:-}" ]] && rm -f "$G0_LOG"
}
trap cleanup EXIT

OVERALL_FAIL=0
G0_STATUS_FILE="$REPORT_DIR/.g0-status"
G1_STATUS_FILE="$REPORT_DIR/.g1-status"
G1_RESULTS_JSON="$REPORT_DIR/.g1-results.json"
G2_STATUS_FILE="$REPORT_DIR/.g2-status"
G2_DETAIL_FILE="$REPORT_DIR/.g2-detail"

# G0 & G1: When running both stages together (e.g., PR checks), overlap read-only G0 static
# analysis with G1 TLA+/TLC model checking since they share zero mutable state.
OVERLAP_G0_G1=0
if [[ -z "$ONLY_STAGE" && "$SKIP_STATIC" -eq 0 ]]; then
  OVERLAP_G0_G1=1
fi

G0_STATUS="skipped"
G0_PID=""
G0_LOG=""
if want_stage g0; then
  if [[ "$SKIP_STATIC" -eq 0 ]]; then
    if [[ "$OVERLAP_G0_G1" -eq 1 ]]; then
      G0_LOG="$(mktemp "${TMPDIR:-/tmp}/reader-g0.XXXXXX")"
      "$ROOT/Scripts/static-analysis.sh" >"$G0_LOG" 2>&1 &
      G0_PID=$!
    else
      if "$ROOT/Scripts/static-analysis.sh"; then
        G0_STATUS="pass"
      else
        G0_STATUS="fail"
        OVERALL_FAIL=1
      fi
      printf '%s' "$G0_STATUS" > "$G0_STATUS_FILE"
    fi
  else
    printf '%s' "$G0_STATUS" > "$G0_STATUS_FILE"
  fi
elif [[ -f "$G0_STATUS_FILE" ]]; then
  G0_STATUS="$(cat "$G0_STATUS_FILE")"
fi

# G1: TLA+ / TLC Model Checking + Mandatory Canary Kill Proofs
G1_STATUS="skipped"
if want_stage g1; then
  echo "==> G1: TLA+/TLC model checking (mode=$MODE, workers=$TLC_WORKERS, heap=$TLC_XMX, meta=$META_BASE)"
  G1_STATUS="pass"
  if ! python3 - "$ROOT" "$JAVA_BIN" "$TLA_JAR" "$TLC_WORKERS" "$TLC_XMX" "$SCRATCH_META" "$MODE" "$SINGLE_MODEL" "$G1_RESULTS_JSON" <<'PY'
import concurrent.futures
import json
import os
import pathlib
import re
import subprocess
import sys
import time

root = pathlib.Path(sys.argv[1])
java_bin = sys.argv[2]
tla_jar = sys.argv[3]
workers = sys.argv[4]
tlc_xmx = sys.argv[5]
meta_root = pathlib.Path(sys.argv[6])
mode = sys.argv[7]
single_model = sys.argv[8]
out_path = pathlib.Path(sys.argv[9])

manifest = json.loads((root / "formal/manifest.json").read_text(encoding="utf-8"))
models = manifest["models"]
if single_model:
    models = [m for m in models if m["name"] == single_model]
    if not models:
        print(f"FAIL: unknown model {single_model!r}", file=sys.stderr)
        sys.exit(2)

# Run independent TLC model + canary JVM invocations concurrently in standard mode.
# Smaller models and canaries finish in ~1s, freeing cores for the largest model (ReaderClientSync).
parallel_jobs = 1 if mode == "deep" else min(len(models) * 2, max(1, int(os.environ.get("TLC_PARALLEL_JOBS", "6"))))
per_tlc_workers = str(max(2, int(workers))) if mode == "standard" else str(workers)
per_tlc_xmx = "1g" if (parallel_jobs > 1 and mode == "standard") else tlc_xmx

def run_tlc(spec_rel, cfg_rel, tag):
    spec_path = root / spec_rel
    cfg_path = root / cfg_rel
    meta_dir = meta_root / tag
    meta_dir.mkdir(parents=True, exist_ok=True)
    cmd = [
        java_bin,
        "-XX:+UseParallelGC",
        f"-Xmx{per_tlc_xmx}",
        "-cp",
        tla_jar,
        "tlc2.TLC",
        "-noGenerateSpecTE",
        "-workers",
        per_tlc_workers,
        "-cleanup",
        "-metadir",
        str(meta_dir),
        "-config",
        str(cfg_path),
        str(spec_path),
    ]
    t0 = time.monotonic()
    proc = subprocess.run(cmd, cwd=spec_path.parent, capture_output=True, text=True)
    elapsed = round(time.monotonic() - t0, 2)
    output = proc.stdout + "\n" + proc.stderr
    states_gen = None
    states_distinct = None
    diameter = None
    m = re.search(r"(\d+)\s+states generated,\s+(\d+)\s+distinct states found", output)
    if m:
        states_gen = int(m.group(1))
        states_distinct = int(m.group(2))
    md = re.search(r"depth of the complete state graph search is\s+(\d+)", output)
    if md:
        diameter = int(md.group(1))
    violated = None
    mv = re.search(r"Error:\s+(?:Invariant|Temporal property|Deadlock)\s+([A-Za-z0-9_]+)?\s*(?:is violated|reached)", output)
    if mv:
        violated = mv.group(1) or "Deadlock"
    return proc.returncode, elapsed, states_gen, states_distinct, diameter, violated, output

tasks = []
for idx, model in enumerate(models):
    name = model["name"]
    cfg_key = "deep_config" if mode == "deep" else "config"
    tasks.append((idx, "model", model["spec"], model[cfg_key], f"{name}-{mode}"))
    tasks.append((idx, "canary", model["spec"], model["canary_config"], f"{name}-canary"))

outputs = {}
if parallel_jobs > 1:
    with concurrent.futures.ThreadPoolExecutor(max_workers=parallel_jobs) as pool:
        futs = {
            pool.submit(run_tlc, spec_rel, cfg_rel, tag): (idx, kind)
            for idx, kind, spec_rel, cfg_rel, tag in tasks
        }
        for fut in concurrent.futures.as_completed(futs):
            outputs[futs[fut]] = fut.result()
else:
    for idx, kind, spec_rel, cfg_rel, tag in tasks:
        outputs[(idx, kind)] = run_tlc(spec_rel, cfg_rel, tag)

results = []
failed = False
for idx, model in enumerate(models):
    name = model["name"]
    cfg_key = "deep_config" if mode == "deep" else "config"
    cfg_rel = model[cfg_key]
    spec_rel = model["spec"]
    rc, elapsed, gen, distinct, diam, violated, out = outputs[(idx, "model")]
    model_ok = rc == 0 and "Model checking completed. No error has been found." in out
    if model_ok:
        print(f"  [PASS] {name} ({mode}): {gen} generated, {distinct} distinct, depth={diam}, {elapsed}s")
    else:
        print(f"  [FAIL] {name} ({mode}): exit={rc}, violated={violated}, {elapsed}s", file=sys.stderr)
        print(out[-2500:], file=sys.stderr)
        failed = True

    canary_rel = model["canary_config"]
    expected_inv = model["canary_expected_invariant"]
    crc, celapsed, cgen, cdistinct, _, cviolated, cout = outputs[(idx, "canary")]
    canary_killed = (crc != 0) and (expected_inv in cout)
    if canary_killed:
        print(f"  [KILL] {name} canary rejected as expected ({expected_inv}, {celapsed}s)")
    else:
        print(
            f"  [FAIL] {name} canary was NOT killed on {expected_inv!r} (exit={crc}, violated={cviolated})!",
            file=sys.stderr,
        )
        print(cout[-2000:], file=sys.stderr)
        failed = True

    results.append({
        "name": name,
        "mode": mode,
        "spec": spec_rel,
        "config": cfg_rel,
        "status": "pass" if model_ok else "fail",
        "states_generated": gen,
        "distinct_states": distinct,
        "diameter": diam,
        "elapsed_sec": elapsed,
        "violated": violated,
        "canary_config": canary_rel,
        "canary_expected_invariant": expected_inv,
        "canary_killed": canary_killed,
        "canary_violated": cviolated,
        "canary_elapsed_sec": celapsed,
        "covered_files": model.get("covered_files", []),
        "properties": model.get("properties", []),
        "bounds": model.get("bounds", {}),
    })

out_path.write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
if failed:
    sys.exit(1)
PY
  then
    G1_STATUS="fail"
    OVERALL_FAIL=1
  fi
  printf '%s' "$G1_STATUS" > "$G1_STATUS_FILE"
elif [[ -f "$G1_STATUS_FILE" ]]; then
  G1_STATUS="$(cat "$G1_STATUS_FILE")"
fi

if [[ -n "$G0_PID" ]]; then
  if wait "$G0_PID"; then
    G0_STATUS="pass"
  else
    G0_STATUS="fail"
    OVERALL_FAIL=1
  fi
  cat "$G0_LOG"
  rm -f "$G0_LOG"
  printf '%s' "$G0_STATUS" > "$G0_STATUS_FILE"
fi

# G2: Swift & Mobile TypeScript Formal Harnesses
G2_STATUS="skipped"
G2_DETAIL="skipped via --skip-code"
if want_stage g2; then
  if [[ "$SKIP_CODE" -eq 0 ]]; then
    echo "==> G2: Swift ReaderCore/ReaderSync & mobile TypeScript formal conformance harnesses"
    if [[ "$MODE" == "deep" ]]; then
      export FORMAL_CASES="${FORMAL_CASES:-2500}"
    else
      export FORMAL_CASES="${FORMAL_CASES:-200}"
    fi
    export FORMAL_SEED="${FORMAL_SEED:-1337}"
    echo "  Settings: FORMAL_CASES=$FORMAL_CASES FORMAL_SEED=$FORMAL_SEED"

    G2_FAIL=0
    CORE_ARGS=(--parallel)
    SYNC_ARGS=(--parallel)
    if [[ -n "${READER_SWIFTPM_CACHE:-}" ]]; then
      CORE_ARGS=(--scratch-path "$READER_SWIFTPM_CACHE/ReaderCore" --parallel)
      SYNC_ARGS=(--scratch-path "$READER_SWIFTPM_CACHE/ReaderSync" --parallel)
    fi
    G2_TMP="$(mktemp -d "${TMPDIR:-/tmp}/reader-formal-g2.XXXXXX")"
    CORE_LOG="$G2_TMP/core.log"
    SYNC_LOG="$G2_TMP/sync.log"
    MOBILE_LOG="$G2_TMP/mobile.log"

    swift test --package-path "$ROOT/Packages/ReaderCore" "${CORE_ARGS[@]}" >"$CORE_LOG" 2>&1 &
    CORE_PID=$!
    swift test --package-path "$ROOT/Packages/ReaderSync" "${SYNC_ARGS[@]}" >"$SYNC_LOG" 2>&1 &
    SYNC_PID=$!
    MOBILE_PID=""
    MOBILE_NOTE="mobile skipped locally"
    if [[ -d "$ROOT/apps/mobile/node_modules" ]]; then
      (cd "$ROOT/apps/mobile" && npm run test:formal) >"$MOBILE_LOG" 2>&1 &
      MOBILE_PID=$!
    elif [[ "${CI:-}" == "true" ]]; then
      echo "FAIL: apps/mobile/node_modules missing in CI" >&2
      MOBILE_NOTE="mobile MISSING in CI"
      G2_FAIL=1
    else
      echo "  [WARN] apps/mobile/node_modules not present locally; skipping mobile test:formal"
    fi

    CORE_NOTE="ReaderCore PASS"
    if ! wait "$CORE_PID"; then
      CORE_NOTE="ReaderCore FAIL"
      G2_FAIL=1
    fi
    cat "$CORE_LOG"

    SYNC_NOTE="ReaderSync PASS"
    if ! wait "$SYNC_PID"; then
      SYNC_NOTE="ReaderSync FAIL"
      G2_FAIL=1
    fi
    cat "$SYNC_LOG"

    if [[ -n "$MOBILE_PID" ]]; then
      if wait "$MOBILE_PID"; then
        MOBILE_NOTE="mobile PASS"
      else
        MOBILE_NOTE="mobile FAIL"
        G2_FAIL=1
      fi
      cat "$MOBILE_LOG"
    fi
    rm -rf "$G2_TMP"

    G2_DETAIL="${CORE_NOTE}, ${SYNC_NOTE}, ${MOBILE_NOTE} (FORMAL_CASES=$FORMAL_CASES, seed=$FORMAL_SEED)"
    if [[ "$G2_FAIL" -eq 0 ]]; then
      G2_STATUS="pass"
    else
      G2_STATUS="fail"
      OVERALL_FAIL=1
    fi
  fi
  printf '%s' "$G2_STATUS" > "$G2_STATUS_FILE"
  printf '%s' "$G2_DETAIL" > "$G2_DETAIL_FILE"
else
  [[ -f "$G2_STATUS_FILE" ]] && G2_STATUS="$(cat "$G2_STATUS_FILE")"
  [[ -f "$G2_DETAIL_FILE" ]] && G2_DETAIL="$(cat "$G2_DETAIL_FILE")"
fi

if [[ -n "$ONLY_STAGE" && "$ONLY_STAGE" != "g3" ]]; then
  if [[ "$OVERALL_FAIL" -ne 0 ]]; then
    echo "==> Formal verification stage $ONLY_STAGE FAILED." >&2
    exit 1
  fi
  echo "==> Formal verification stage $ONLY_STAGE PASSED."
  exit 0
fi

# G3: Anti-cheat guard + drift check
echo "==> G3: Anti-cheat guard & spec-to-code drift detection"
G3_STATUS="pass"
if ! "$ROOT/Scripts/verify-harness-guard.sh"; then
  G3_STATUS="fail"
  OVERALL_FAIL=1
fi
DRIFT_JSON="$("$ROOT/Scripts/check-formal-drift.sh" --json)"
if [[ ! -f "$G1_RESULTS_JSON" ]]; then
  printf '[]\n' > "$G1_RESULTS_JSON"
fi

# Generate formal-report.json and formal-report.md
python3 - "$ROOT" "$REPORT_DIR" "$MODE" "$G0_STATUS" "$G1_STATUS" "$G2_STATUS" "$G2_DETAIL" "$G3_STATUS" "$G1_RESULTS_JSON" "$DRIFT_JSON" "$ACTUAL_SHA" <<'PY'
import datetime
import json
import os
import pathlib
import subprocess
import sys

root = pathlib.Path(sys.argv[1])
report_dir = pathlib.Path(sys.argv[2])
mode = sys.argv[3]
g0_status = sys.argv[4]
g1_status = sys.argv[5]
g2_status = sys.argv[6]
g2_detail = sys.argv[7]
g3_status = sys.argv[8]
g1_results = json.loads(pathlib.Path(sys.argv[9]).read_text(encoding="utf-8"))
drift = json.loads(sys.argv[10])
tla_sha = sys.argv[11]

head_sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
short_sha = head_sha[:7]
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

report = {
    "repo": "ArturoKuang/reader",
    "generated_at": now,
    "commit": head_sha,
    "mode": mode,
    "tla2tools_sha256": tla_sha,
    "gates": {
        "G0_static_analysis": g0_status,
        "G1_tla_models": g1_status,
        "G2_code_harnesses": g2_status,
        "G2_detail": g2_detail,
        "G3_anti_cheat_guard": g3_status,
        "G3_drift": drift,
    },
    "models": g1_results,
}

json_path = report_dir / "formal-report.json"
md_path = report_dir / "formal-report.md"
json_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

lines = [
    f"# Formal Verification Report — `reader` (`{short_sha}`)",
    "",
    f"- **Mode:** `{mode}` | **Timestamp:** `{now}` | **TLC `tla2tools.jar`:** `{tla_sha[:12]}...`",
    f"- **G0 Static Analysis & Code Quality Ratchet:** `{g0_status}`",
    f"- **G1 TLA+ Model Checking & Canaries:** `{g1_status}`",
    f"- **G2 Code Conformance Harnesses:** `{g2_status}` ({g2_detail})",
    f"- **G3 Anti-Cheat Guard:** `{g3_status}` | **Spec Drift vs `sync_commit` (`{drift['sync_commit'][:7]}`):** `{drift['status']}`",
    "",
    "## TLA+ Models & Negative Canary Proofs",
    "",
    "| Model | Status | States Generated | Distinct States | Depth | Time | Canary Killed (`Expected Invariant`) |",
    "| --- | --- | ---: | ---: | ---: | ---: | --- |",
]
for r in g1_results:
    canary_cell = f"YES (`{r['canary_expected_invariant']}`)" if r["canary_killed"] else f"NO (`{r['canary_expected_invariant']}`)"
    lines.append(
        f"| `{r['name']}` | **{r['status'].upper()}** | {r['states_generated'] or '-'} | {r['distinct_states'] or '-'} | {r['diameter'] or '-'} | {r['elapsed_sec']}s | {canary_cell} |"
    )

if drift.get("drifted_models"):
    lines += ["", "## Spec-to-Code Drift Advisory", ""]
    for item in drift["drifted_models"]:
        lines.append(f"- `{item['model']}` covered files changed since `{drift['sync_commit'][:7]}`: {', '.join('`' + f + '`' for f in item['touched_files'])}")

lines += [
    "",
    "## Verified Properties",
    "",
]
for r in g1_results:
    lines.append(f"### `{r['name']}`")
    for prop in r.get("properties", []):
        if isinstance(prop, dict):
            lines.append(f"- **`{prop.get('name')}`**: {prop.get('summary')} *(Harm prevented: {prop.get('harm')})*")
        else:
            lines.append(f"- `{prop}`")
    lines.append("")

md_text = "\n".join(lines).rstrip() + "\n"
md_path.write_text(md_text, encoding="utf-8")
summary_file = os.environ.get("GITHUB_STEP_SUMMARY")
if summary_file:
    with open(summary_file, "a", encoding="utf-8") as fh:
        fh.write(md_text)

print(f"==> Reports written to {md_path} and {json_path}")
PY
rm -f "$G1_RESULTS_JSON" "$G0_STATUS_FILE" "$G1_STATUS_FILE" "$G2_STATUS_FILE" "$G2_DETAIL_FILE"
if [[ "$OVERALL_FAIL" -ne 0 ]]; then
  echo "==> Reader formal verification FAILED (see $REPORT_DIR/formal-report.md)." >&2
  exit 1
fi
echo "==> Reader formal verification PASSED."
