#!/bin/bash
# perf.sh: manage performance baselines, trend reports, and full benchmark runs (spec §7.8).
#
# Usage:
#   Scripts/perf.sh --update-baseline [--tier L|S] [--include-300mb] [--only <filter>]
#       Record a real baseline on this machine into perf/baselines/<machine-key>.json.
#       This is the ONLY command that writes baseline files.
#   Scripts/perf.sh --report [--limit N] [--machine-key <key>] [--history <path>]
#       Print readable performance trend summaries from history JSONL.
#   Scripts/perf.sh --machine-key
#       Print the deterministic machine key for this host.
#   Scripts/perf.sh [--all] [--tier L|S] [--include-300mb]
#       Run the full benchmark suite against the machine's baseline.
#
# Works with macOS bash 3.2.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORPUS_DIR="${READER_CORPUS_DIR:-$ROOT/build/corpus}"
BENCH_PKG="$ROOT/Packages/ReaderBench"
BENCH_SCRATCH="$ROOT/build/bench-build"

MODE="run"
TIER="L"
INCLUDE_300MB=0
EXPLICIT_SCOPE=0
PASS_ARGS=()

i=1
while [ $i -le $# ]; do
  arg="${!i}"
  case "$arg" in
    -h|--help)
      sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --update-baseline)
      MODE="update-baseline"
      ;;
    --report)
      MODE="report"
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
    --all|--full|--only)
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

swift build --package-path "$BENCH_PKG" --scratch-path "$BENCH_SCRATCH" -c release --product reader-bench >/dev/null
BIN_DIR="$(swift build --package-path "$BENCH_PKG" --scratch-path "$BENCH_SCRATCH" -c release --show-bin-path)"
BIN="$BIN_DIR/reader-bench"

case "$MODE" in
  machine-key)
    exec "$BIN" machine-key
    ;;
  report)
    exec "$BIN" report --repo "$ROOT" ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
    ;;
  update-baseline)
    if [ "$TIER" = "L" ]; then
      if [ "$INCLUDE_300MB" = 1 ]; then
        READER_CORPUS_DIR="$CORPUS_DIR" "$ROOT/Scripts/make-corpus.swift" --tier L --include-300mb >/dev/null
      else
        READER_CORPUS_DIR="$CORPUS_DIR" "$ROOT/Scripts/make-corpus.swift" --tier L >/dev/null
      fi
    fi
    if [ "$EXPLICIT_SCOPE" = 0 ]; then
      PASS_ARGS+=(--all)
    fi
    exec "$BIN" update-baseline --repo "$ROOT" --corpus-dir "$CORPUS_DIR" ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
    ;;
  run)
    if [ "$EXPLICIT_SCOPE" = 0 ]; then
      PASS_ARGS+=(--all)
    fi
    exec "$ROOT/Scripts/bench.sh" ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
    ;;
esac
