#!/usr/bin/env bash
# mac-vm-matrix.sh: Execute pairwise Mac matrix cells across macOS 15 and macOS 26
# tart VMs (spec §§5.1, 7.8 VM caveat, 10, 11).
#
# Usage:
#   Scripts/mac-vm-matrix.sh [--matrix testdata/matrix.json] [--vm-macos15 <name>] \
#     [--vm-macos26 <name>] [--out <dir>] [--dry-run]
#
# Never launched inside PR CI checks (runs in `full` / manual runs only).
# VM timings are recorded for trends only and never fail a run or set tts.* baselines (spec §7.8).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MATRIX_PATH="$ROOT/testdata/matrix.json"
VM_MACOS15="${READER_TART_VM_MACOS15:-reader-macos-15}"
VM_MACOS26="${READER_TART_VM_MACOS26:-reader-macos-26}"
OUT_DIR="${READER_CHECK_LOG_DIR:-/private/tmp/reader-mac-vm-matrix}/mac-vm-matrix-$(date +%Y%m%d-%H%M%S)"
DRY_RUN=0

usage() { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --matrix) MATRIX_PATH="${2:?missing value for --matrix}"; shift 2 ;;
    --vm-macos15) VM_MACOS15="${2:?missing value for --vm-macos15}"; shift 2 ;;
    --vm-macos26) VM_MACOS26="${2:?missing value for --vm-macos26}"; shift 2 ;;
    --out) OUT_DIR="${2:?missing value for --out}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[ -f "$MATRIX_PATH" ] || { echo "FAIL: matrix file missing at $MATRIX_PATH" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 1; }

mkdir -p "$OUT_DIR"

list_mac_cells() {
  python3 - "$MATRIX_PATH" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
cells = data.get("tiers", {}).get("full", {}).get("mac", data.get("cells", []))
for c in cells:
    print("\t".join([
        str(c["id"]),
        str(c.get("os", "")),
        str(c.get("format", "")),
        str(c.get("storage", "")),
        str(c.get("appearance", "")),
        str(c.get("reduceMotion", "")),
        str(c.get("displayScale", "")),
    ]))
PY
}

if [ "$DRY_RUN" = 1 ]; then
  echo "dry-run: Mac VM matrix plan from $MATRIX_PATH:"
  list_mac_cells
  exit 0
fi

if ! command -v tart >/dev/null 2>&1; then
  echo "FAIL: 'tart' CLI is not installed (brew install cirruslabs/cli/tart). Cannot run macOS 15/26 VM matrix." >&2
  exit 1
fi

available_vms="$(tart list --format json 2>/dev/null || true)"
for vm in "$VM_MACOS15" "$VM_MACOS26"; do
  if ! printf '%s' "$available_vms" | grep -q "\"${vm}\""; then
    echo "FAIL: required tart VM image '$vm' is not present locally. Pull/create it before running mac-vm-matrix.sh." >&2
    exit 1
  fi
done

CLONES=()
cleanup() {
  for clone in "${CLONES[@]:-}"; do
    [ -n "$clone" ] || continue
    tart stop "$clone" >/dev/null 2>&1 || true
    tart delete "$clone" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT

run_vm_for_os() {
  local os_label="$1"
  local base_vm="$2"
  local clone_name="reader-matrix-${os_label}-$$"
  echo "==> Cloning tart VM $base_vm -> $clone_name"
  tart clone "$base_vm" "$clone_name"
  CLONES+=("$clone_name")

  tart run --no-graphics --dir="repo:${ROOT}:ro" "$clone_name" >"$OUT_DIR/${clone_name}.log" 2>&1 &
  local vm_ip
  vm_ip="$(tart ip --wait 120 "$clone_name")"
  [ -n "$vm_ip" ] || { echo "FAIL: could not obtain IP for tart VM $clone_name" >&2; exit 1; }

  echo "==> Running Mac matrix cells for $os_label on $vm_ip (VM timings trend-only per spec §7.8)"
  ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null "admin@${vm_ip}" \
    "READER_VM_TREND_ONLY=1 READER_MATRIX_OS='${os_label}' /Volumes/My\\ Shared\\ Files/repo/Scripts/check.sh core sync" \
    >"$OUT_DIR/${os_label}-results.log" 2>&1
}

run_vm_for_os "macOS-15" "$VM_MACOS15"
run_vm_for_os "macOS-26" "$VM_MACOS26"

echo "PASS: mac-vm-matrix completed (artifacts in $OUT_DIR)"
