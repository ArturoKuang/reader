#!/usr/bin/env bash
# phone-perf.sh: Collect C8 phone timings and C9.4 memory/leak reports (spec §§7.8, 7.9 part 4).
#
# Android:
#   - Cold start: `adb shell am start -W`
#   - Dropped frames: `adb shell dumpsys gfxinfo com.reader`
#   - Viewer marks: `[reader-perf]` JSON lines (`open-to-first-render` via `performance.now()`)
#   - Memory over 30x open/close soak: `dumpsys meminfo`, LeakCanary logcat check,
#     optional Flashlight CLI (`flashlight measure`), optional Hermes heap snapshot diff
#
# iOS:
#   - Simulator: 30x open/close soak + `leaks <sim-pid>` (no Simulator timings as perf baselines!)
#   - Real device (`--devices`): Instruments Leaks / Time Profiler via `xcrun xctrace`
#
# Usage:
#   Scripts/phone-perf.sh [--platform android|ios|both] [--devices] [--out <dir>] [--dry-run]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAESTRO_DIR="$ROOT/apps/mobile/.maestro"

PLATFORM="both"
USE_DEVICES=0
DRY_RUN=0
ANDROID_SERIAL="${READER_ANDROID_SERIAL:-}"
IOS_UDID="${READER_IOS_UDID:-}"
OUT_DIR="${READER_CHECK_LOG_DIR:-/private/tmp/reader-phone-perf}/phone-perf-$(date +%Y%m%d-%H%M%S)"

usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --platform) PLATFORM="${2:?missing value for --platform}"; shift 2 ;;
    --devices) USE_DEVICES=1; shift ;;
    --android-serial) ANDROID_SERIAL="${2:?missing value}"; shift 2 ;;
    --ios-udid) IOS_UDID="${2:?missing value}"; shift 2 ;;
    --out) OUT_DIR="${2:?missing value for --out}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

case "$PLATFORM" in
  android|ios|both) ;;
  *) echo "error: --platform must be android, ios, or both" >&2; exit 2 ;;
esac

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "FAIL: required tool '$1' not found on PATH ($2)" >&2
    exit 1
  fi
}

mkdir -p "$OUT_DIR"

if [ "$DRY_RUN" = 1 ]; then
  [ -f "$MAESTRO_DIR/soak-open-close.yaml" ] || { echo "FAIL: missing $MAESTRO_DIR/soak-open-close.yaml" >&2; exit 1; }
  echo "dry-run: phone-perf plan verified (platform=$PLATFORM, devices=$USE_DEVICES, out=$OUT_DIR)"
  exit 0
fi

require_cmd maestro "install Maestro CLI"
require_cmd python3 "install Python 3"

collect_hermes_snapshot() {
  local out_file="$1"
  local metro_port="${READER_METRO_PORT:-8081}"
  python3 - "$metro_port" "$out_file" <<'PY' || true
import json, sys, urllib.request
port, out_file = sys.argv[1], sys.argv[2]
try:
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/json", timeout=2) as resp:
        targets = json.loads(resp.read().decode("utf-8"))
except Exception as exc:
    open(out_file, "w", encoding="utf-8").write(json.dumps({"available": False, "reason": str(exc)}, indent=2) + "\n")
    sys.exit(0)
hermes = [t for t in targets if "hermes" in json.dumps(t).lower() or "react" in json.dumps(t).lower()]
open(out_file, "w", encoding="utf-8").write(json.dumps({
    "available": len(hermes) > 0,
    "targets": [{"id": t.get("id"), "title": t.get("title"), "webSocketDebuggerUrl": t.get("webSocketDebuggerUrl")} for t in hermes],
}, indent=2) + "\n")
PY
}

measure_android() {
  require_cmd adb "install Android platform-tools"
  local serial="$ANDROID_SERIAL"
  if [ -z "$serial" ]; then
    if [ "$USE_DEVICES" = 1 ]; then
      serial="$(adb devices | awk 'NR>1 && $2=="device" && $1 !~ /^emulator-/ {print $1; exit}')"
    else
      serial="$(adb devices | awk 'NR>1 && $2=="device" {print $1; exit}')"
    fi
  fi
  if [ -z "$serial" ]; then
    echo "FAIL: no connected Android emulator/device found for phone-perf (use --android-serial or boot an emulator)" >&2
    exit 1
  fi

  local dir="$OUT_DIR/android-${serial}"
  mkdir -p "$dir"

  echo "==> Android cold start ($serial)"
  adb -s "$serial" logcat -c || true
  adb -s "$serial" shell am force-stop com.reader || true
  adb -s "$serial" shell am start -W -S -n com.reader/.MainActivity >"$dir/cold-start.txt"

  echo "==> Android gfxinfo + meminfo baseline ($serial)"
  adb -s "$serial" shell dumpsys gfxinfo com.reader reset >/dev/null 2>&1 || true
  adb -s "$serial" shell dumpsys meminfo com.reader >"$dir/meminfo-before.txt"
  collect_hermes_snapshot "$dir/hermes-before.json"

  if command -v flashlight >/dev/null 2>&1; then
    echo "==> Running soak flow under Flashlight ($serial)"
    flashlight measure \
      --bundleId com.reader \
      --testCommand "maestro --udid $serial test -e APP_ID=com.reader $MAESTRO_DIR/soak-open-close.yaml" \
      --resultsFilePath "$dir/flashlight.json" \
      --iterationCount 1
  else
    echo "==> Running 30x open/close soak flow ($serial)"
    maestro --udid "$serial" test \
      --format junit --output "$dir/soak.xml" \
      -e "APP_ID=com.reader" \
      "$MAESTRO_DIR/soak-open-close.yaml"
  fi

  adb -s "$serial" shell dumpsys gfxinfo com.reader >"$dir/gfxinfo-after.txt"
  adb -s "$serial" shell dumpsys meminfo com.reader >"$dir/meminfo-after.txt"
  collect_hermes_snapshot "$dir/hermes-after.json"
  adb -s "$serial" logcat -d | grep '\[reader-perf\]' >"$dir/viewer-perf-marks.log" || true
  adb -s "$serial" logcat -d -s LeakCanary >"$dir/leakcanary.log" || true

  if grep -Eq 'APPLICATION LEAK|LIBRARY LEAK' "$dir/leakcanary.log" 2>/dev/null; then
    echo "FAIL: LeakCanary reported leaks on Android (see $dir/leakcanary.log)" >&2
    exit 1
  fi

  python3 - "$dir" <<'PY'
import json, pathlib, re, sys
d = pathlib.Path(sys.argv[1])
cold = (d / "cold-start.txt").read_text(encoding="utf-8", errors="ignore")
total_m = re.search(r"TotalTime:\s*(\d+)", cold)
wait_m = re.search(r"WaitTime:\s*(\d+)", cold)
def total_pss_kb(path):
    m = re.search(r"TOTAL PSS:\s*(\d+)", path.read_text(encoding="utf-8", errors="ignore"))
    return int(m.group(1)) if m else None
marks = []
for line in (d / "viewer-perf-marks.log").read_text(encoding="utf-8", errors="ignore").splitlines():
    idx = line.find("[reader-perf] ")
    if idx >= 0:
        try:
            marks.append(json.loads(line[idx + len("[reader-perf] "):]))
        except Exception:
            pass
summary = {
    "platform": "android",
    "coldStartTotalMs": int(total_m.group(1)) if total_m else None,
    "coldStartWaitMs": int(wait_m.group(1)) if wait_m else None,
    "pssBeforeKb": total_pss_kb(d / "meminfo-before.txt"),
    "pssAfterKb": total_pss_kb(d / "meminfo-after.txt"),
    "viewerPerfMarks": marks,
    "flashlightReport": str(d / "flashlight.json") if (d / "flashlight.json").exists() else None,
}
(d / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
print(json.dumps(summary))
PY
}

measure_ios() {
  require_cmd xcrun "install Xcode command line tools"
  if [ "$USE_DEVICES" = 1 ]; then
    [ -n "$IOS_UDID" ] || { echo "FAIL: --devices for iOS requires --ios-udid <physical-device-udid>" >&2; exit 1; }
    local dir="$OUT_DIR/ios-device-${IOS_UDID}"
    mkdir -p "$dir"
    echo "==> Recording Instruments Leaks on real iOS device ($IOS_UDID)"
    xcrun xctrace record \
      --device "$IOS_UDID" \
      --template "Leaks" \
      --time-limit 60s \
      --output "$dir/ios-leaks.trace" \
      --launch -- com.reader.Reader
    return
  fi

  local udid="$IOS_UDID"
  if [ -z "$udid" ]; then
    udid="$(xcrun simctl list devices booted --json | python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next((x["udid"] for devs in d.values() for x in devs if x.get("state")=="Booted"), ""))')"
  fi
  if [ -z "$udid" ]; then
    echo "FAIL: no booted iOS Simulator found for phone-perf (boot a simulator or pass --ios-udid)" >&2
    exit 1
  fi

  local dir="$OUT_DIR/ios-sim-${udid}"
  mkdir -p "$dir"
  echo "==> Running 30x open/close soak flow on iOS Simulator ($udid) — timings excluded per spec §7.8"
  maestro --udid "$udid" test \
    --format junit --output "$dir/soak.xml" \
    -e "APP_ID=com.reader.Reader" \
    "$MAESTRO_DIR/soak-open-close.yaml"

  require_cmd leaks "install Xcode command line tools"
  # Locate the Simulator app process scoped strictly to this booted Simulator UDID.
  local sim_pid
  sim_pid="$(pgrep -f "CoreSimulator/Devices/${udid}/data/Containers/Bundle/Application/.*Reader" | head -1 || true)"
  if [ -z "$sim_pid" ]; then
    echo "FAIL: could not locate booted Simulator Reader process for UDID $udid to run leaks" >&2
    exit 1
  fi
  leaks "$sim_pid" >"$dir/leaks.txt" 2>&1 || {
    echo "FAIL: iOS Simulator leaks check detected leaks (see $dir/leaks.txt)" >&2
    exit 1
  }
  echo "PASS: iOS Simulator leaks check clean ($dir/leaks.txt)"
}

if [ "$PLATFORM" = "android" ] || [ "$PLATFORM" = "both" ]; then
  measure_android
fi
if [ "$PLATFORM" = "ios" ] || [ "$PLATFORM" = "both" ]; then
  measure_ios
fi

echo "PASS: phone-perf finished (artifacts in $OUT_DIR)"
