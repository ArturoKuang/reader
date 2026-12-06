#!/bin/bash
# bench.sh: build and run ReaderBench core benchmarks in Release mode.
#
# Usage:
#   Scripts/bench.sh                     Run benchmarks for changed files (or all if no diff base)
#   Scripts/bench.sh --all               Run every core benchmark for the tier
#   Scripts/bench.sh --only reanchor.apply
#   Scripts/bench.sh --tier S --all      Fast tier S mode (uses committed small corpus)
#   Scripts/bench.sh --tier L --include-300mb --all
#
# Works with macOS bash 3.2.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORPUS_DIR="${READER_CORPUS_DIR:-$ROOT/build/corpus}"
BENCH_PKG="$ROOT/Packages/ReaderBench"
if [ -n "${READER_SWIFTPM_CACHE:-}" ]; then
  BENCH_SCRATCH="$READER_SWIFTPM_CACHE/ReaderBench-release"
else
  BENCH_SCRATCH="$ROOT/build/bench-build"
fi

TIER="L"
INCLUDE_300MB=0
EXPLICIT_SCOPE=0
WANT_CHANGED=0
IS_INFO_ONLY=0
PASS_ARGS=()

i=1
while [ $i -le $# ]; do
  arg="${!i}"
  case "$arg" in
    -h|--help)
      sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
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
    --all|--full|--only|--changed-files|--changed-file)
      EXPLICIT_SCOPE=1
      PASS_ARGS+=("$arg")
      if [ "$arg" != "--all" ] && [ "$arg" != "--full" ]; then
        i=$((i + 1))
        PASS_ARGS+=("${!i:-}")
      fi
      ;;
    --changed)
      WANT_CHANGED=1
      EXPLICIT_SCOPE=1
      ;;
    --list|list|machine-key|report|select-changed)
      IS_INFO_ONLY=1
      PASS_ARGS+=("$arg")
      ;;
    *)
      PASS_ARGS+=("$arg")
      ;;
  esac
  i=$((i + 1))
done

# Default mode: auto-select benchmarks from changed files when no explicit filter was passed.
if [ "$EXPLICIT_SCOPE" = 0 ] && [ "$IS_INFO_ONLY" = 0 ]; then
  WANT_CHANGED=1
fi

if [ "$WANT_CHANGED" = 1 ] && [ "$IS_INFO_ONLY" = 0 ]; then
  BASE=""
  if [ "${GITHUB_EVENT_NAME:-}" = "pull_request" ] && git -C "$ROOT" rev-parse --verify HEAD^2 >/dev/null 2>&1; then
    BASE="$(git -C "$ROOT" rev-parse HEAD^1)"
  elif [ -n "${READER_DIFF_BASE:-}" ] && git -C "$ROOT" rev-parse --verify "$READER_DIFF_BASE" >/dev/null 2>&1; then
    BASE="$(git -C "$ROOT" merge-base HEAD "$READER_DIFF_BASE" 2>/dev/null || printf '%s' "$READER_DIFF_BASE")"
  elif git -C "$ROOT" rev-parse --verify origin/main >/dev/null 2>&1; then
    BASE="$(git -C "$ROOT" merge-base HEAD origin/main 2>/dev/null || true)"
  elif git -C "$ROOT" rev-parse --verify github/main >/dev/null 2>&1; then
    BASE="$(git -C "$ROOT" merge-base HEAD github/main 2>/dev/null || true)"
  fi

  CHANGED_LIST=""
  if [ -n "$BASE" ]; then
    CHANGED_LIST="$({
      git -C "$ROOT" diff --name-only "$BASE"
      git -C "$ROOT" diff --name-only HEAD
      git -C "$ROOT" diff --cached --name-only
      git -C "$ROOT" ls-files --others --exclude-standard
    } | sort -u)"
  else
    CHANGED_LIST="$({
      git -C "$ROOT" diff --name-only HEAD 2>/dev/null || true
      git -C "$ROOT" diff --cached --name-only 2>/dev/null || true
    } | sort -u)"
  fi

  if [ -n "$CHANGED_LIST" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      PASS_ARGS+=(--changed-file "$f")
    done <<EOF
$CHANGED_LIST
EOF
  else
    PASS_ARGS+=(--all)
  fi
fi

# Ensure tier L corpus + annotation sets exist and are cached before running tier L benchmarks.
if [ "$IS_INFO_ONLY" = 0 ] && [ "$TIER" = "L" ]; then
  CORPUS_BIN=""
  if [ -n "${READER_SWIFTPM_CACHE:-}" ] && [ -x "$READER_SWIFTPM_CACHE/CorpusTool/debug/ReaderCorpus" ]; then
    if [ -z "$(find "$ROOT/Scripts/CorpusTool" -maxdepth 3 \( -name '*.swift' -o -name 'Package.swift' \) -newer "$READER_SWIFTPM_CACHE/CorpusTool/debug/ReaderCorpus" 2>/dev/null)" ]; then
      CORPUS_BIN="$READER_SWIFTPM_CACHE/CorpusTool/debug/ReaderCorpus"
    fi
  fi
  if [ -n "$CORPUS_BIN" ]; then
    if [ "$INCLUDE_300MB" = 1 ]; then
      READER_CORPUS_DIR="$CORPUS_DIR" "$CORPUS_BIN" "$ROOT" --tier L --include-300mb >/dev/null
    else
      READER_CORPUS_DIR="$CORPUS_DIR" "$CORPUS_BIN" "$ROOT" --tier L >/dev/null
    fi
  elif [ "$INCLUDE_300MB" = 1 ]; then
    READER_CORPUS_DIR="$CORPUS_DIR" "$ROOT/Scripts/make-corpus.swift" --tier L --include-300mb >/dev/null
  else
    READER_CORPUS_DIR="$CORPUS_DIR" "$ROOT/Scripts/make-corpus.swift" --tier L >/dev/null
  fi
fi

BENCH_BIN=""
if [ -x "$BENCH_SCRATCH/release/reader-bench" ]; then
  if [ -z "$(find "$BENCH_PKG/Sources" "$BENCH_PKG/Package.swift" "$ROOT/Packages/ReaderCore/Sources" "$ROOT/Packages/ReaderSync/Sources" "$ROOT/Packages/ReaderTestSupport/Sources" -maxdepth 4 \( -name '*.swift' -o -name 'Package.swift' -o -name 'Package.resolved' \) -newer "$BENCH_SCRATCH/release/reader-bench" -print -quit 2>/dev/null || true)" ]; then
    BENCH_BIN="$BENCH_SCRATCH/release/reader-bench"
  fi
fi
if [ -z "$BENCH_BIN" ]; then
  swift build --package-path "$BENCH_PKG" --scratch-path "$BENCH_SCRATCH" -c release --product reader-bench >/dev/null
  if [ -x "$BENCH_SCRATCH/release/reader-bench" ]; then
    BENCH_BIN="$BENCH_SCRATCH/release/reader-bench"
  else
    BIN_DIR="$(swift build --package-path "$BENCH_PKG" --scratch-path "$BENCH_SCRATCH" -c release --show-bin-path)"
    BENCH_BIN="$BIN_DIR/reader-bench"
  fi
fi

exec "$BENCH_BIN" --repo "$ROOT" --corpus-dir "$CORPUS_DIR" ${PASS_ARGS[@]+"${PASS_ARGS[@]}"}
