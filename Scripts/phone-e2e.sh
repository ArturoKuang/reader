#!/usr/bin/env bash
# phone-e2e.sh: Run C7 Phone end-to-end Maestro flows against fake-sync-server.ts
# seeded from testdata/corpus/manifest.json across >=2 screen sizes per platform (spec §7.7).
#
# Usage:
#   Scripts/phone-e2e.sh [options]
#
# Options:
#   --platform android|ios|both   Target platform(s) (default: both)
#   --tier S|L                    Corpus tier to seed & verify (default: S)
#   --devices                     Opt-in physical USB devices (Q1: no paid device farms)
#   --android-avds a,b            Comma-separated Android arm64 AVDs (>=2 screen sizes)
#   --ios-sims "a,b"              Comma-separated iOS Simulator names/UDIDs (>=2 screen sizes)
#   --android-apk <path>          Debug Android APK to install (required unless already installed)
#   --ios-app <path>              Debug iOS Simulator .app to install (required unless already installed)
#   --out <dir>                   Report & JUnit output directory
#   --metro-host <host:port>      Metro host for Android debug builds, re-sent after each
#                                 clearState launch (default: $READER_METRO_HOST; unset = 10.0.2.2:8081)
#   --dry-run                     Validate manifest, flows, and fake server without booting devices
#   -h, --help                    Show this help
#
# Note: Never launched inside PR CI checks (runs in `full` / manual runs only).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST="$ROOT/testdata/corpus/manifest.json"
MAESTRO_DIR="$ROOT/apps/mobile/.maestro"
MOBILE_DIR="$ROOT/apps/mobile"

PLATFORM="both"
TIER="S"
USE_DEVICES=0
DRY_RUN=0
ANDROID_AVDS="${READER_ANDROID_AVDS:-Reader_Phone_arm64,Reader_Tablet_arm64}"
IOS_SIMS="${READER_IOS_SIMS:-iPhone 16,iPad Air 11-inch (M2)}"
ANDROID_APK="${READER_ANDROID_APK:-}"
IOS_APP="${READER_IOS_APP:-}"
METRO_HOST="${READER_METRO_HOST:-}"
OUT_DIR="${READER_CHECK_LOG_DIR:-/private/tmp/reader-phone-e2e}/phone-e2e-$(date +%Y%m%d-%H%M%S)"

usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --platform) PLATFORM="${2:?missing value for --platform}"; shift 2 ;;
    --tier) TIER="${2:?missing value for --tier}"; shift 2 ;;
    --devices) USE_DEVICES=1; shift ;;
    --android-avds) ANDROID_AVDS="${2:?missing value for --android-avds}"; shift 2 ;;
    --ios-sims) IOS_SIMS="${2:?missing value for --ios-sims}"; shift 2 ;;
    --android-apk) ANDROID_APK="${2:?missing value for --android-apk}"; shift 2 ;;
    --ios-app) IOS_APP="${2:?missing value for --ios-app}"; shift 2 ;;
    --out) OUT_DIR="${2:?missing value for --out}"; shift 2 ;;
    --metro-host) METRO_HOST="${2:?missing value for --metro-host}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

case "$PLATFORM" in
  android|ios|both) ;;
  *) echo "error: --platform must be android, ios, or both (got '$PLATFORM')" >&2; exit 2 ;;
esac

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "FAIL: required tool '$1' not found on PATH ($2)" >&2
    exit 1
  fi
}

[ -f "$MANIFEST" ] || { echo "FAIL: corpus manifest missing at $MANIFEST" >&2; exit 1; }
[ -d "$MAESTRO_DIR" ] || { echo "FAIL: Maestro flows missing at $MAESTRO_DIR" >&2; exit 1; }
[ -d "$MOBILE_DIR/node_modules" ] || { echo "FAIL: run 'npm ci --prefix apps/mobile' first" >&2; exit 1; }

require_cmd node "install Node.js"
require_cmd python3 "install Python 3"

mkdir -p "$OUT_DIR"

FAKE_PID=""
FAKE_PORT=""
STARTED_EMULATORS=()

cleanup() {
  local status=$?
  if [ -n "$FAKE_PORT" ]; then
    curl -sf -X POST "http://127.0.0.1:${FAKE_PORT}/_admin/shutdown" >/dev/null 2>&1 || true
  fi
  if [ -n "$FAKE_PID" ] && kill -0 "$FAKE_PID" 2>/dev/null; then
    wait "$FAKE_PID" || status=1
  fi
  for pid in "${STARTED_EMULATORS[@]:-}"; do
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  done
  exit "$status"
}
trap cleanup EXIT

start_fake_server() {
  local server_log="$OUT_DIR/fake-sync-server.log"
  local port_file="$OUT_DIR/fake-sync-server.port"
  rm -f "$port_file"
  FAKE_VALIDATE=1 "$MOBILE_DIR/node_modules/.bin/tsx" \
    "$MOBILE_DIR/scripts/fake-sync-server.ts" \
    --port 0 \
    --server-id srv_phone_e2e \
    --validate \
    --seed-manifest "$MANIFEST" \
    --seed-platform phone \
    --seed-tier "$TIER" \
    --skip-broken \
    >"$port_file" 2>"$server_log" &
  FAKE_PID=$!

  local waited=0
  while [ "$waited" -lt 100 ]; do
    if [ -s "$port_file" ]; then
      FAKE_PORT="$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["port"])' "$port_file" 2>/dev/null || true)"
      if [ -n "$FAKE_PORT" ]; then
        echo "fake-sync-server listening on 127.0.0.1:${FAKE_PORT} (FAKE_VALIDATE=1)"
        return 0
      fi
    fi
    if ! kill -0 "$FAKE_PID" 2>/dev/null; then
      echo "FAIL: fake-sync-server exited early (see $server_log)" >&2
      cat "$server_log" >&2 || true
      exit 1
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  echo "FAIL: timed out waiting for fake-sync-server port (see $server_log)" >&2
  exit 1
}

mint_pair_url() {
  local base_url="$1"
  python3 - "$FAKE_PORT" "$base_url" <<'PY'
import json, sys, urllib.parse, urllib.request
port, base_url = sys.argv[1], sys.argv[2]
req = urllib.request.Request(
    f"http://127.0.0.1:{port}/v1/reader/pair/token",
    data=json.dumps({"kind": "phone"}).encode("utf-8"),
    headers={"content-type": "application/json"},
    method="POST",
)
with urllib.request.urlopen(req, timeout=10) as resp:
    data = json.loads(resp.read().decode("utf-8"))
qr = data["qr"]
parsed = urllib.parse.urlparse(qr)
params = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
params["url"] = [base_url]
query = urllib.parse.urlencode({k: v[0] for k, v in params.items()})
print(f"readersync://pair?{query}")
PY
}

list_phone_corpus_cases() {
  python3 - "$MANIFEST" "$TIER" <<'PY'
import json, sys
manifest = json.load(open(sys.argv[1], encoding="utf-8"))
tier = sys.argv[2]
for book in manifest.get("books", []):
    if "phone" not in book.get("platforms", []):
        continue
    if book.get("tier") != tier:
        continue
    expect = book.get("expect", {})
    if not expect.get("opens", False):
        continue
    fmt = book["format"]
    pages = expect.get("pages")
    expected_pos = f"p. 1 of {pages}" if (fmt == "pdf" and pages) else ("Chapter 1" if fmt == "epub" else "")
    title = book.get("title") or book["id"]
    print(f"{book['id']}\t{title}\t{expected_pos}")
PY
}

if [ "$DRY_RUN" = 1 ]; then
  start_fake_server
  state="$(curl -sf "http://127.0.0.1:${FAKE_PORT}/_admin/state")"
  echo "dry-run: fake-sync-server state: $state"
  echo "dry-run: phone corpus books (tier $TIER):"
  list_phone_corpus_cases
  echo "dry-run: Maestro flows validated under $MAESTRO_DIR"
  exit 0
fi

require_cmd maestro "install Maestro CLI (https://maestro.mobile.dev)"
require_cmd curl "install curl"

run_maestro_suite_for_target() {
  local plat="$1"
  local udid="$2"
  local app_id="$3"
  local sync_base="$4"
  local label="$5"
  local target_out="$OUT_DIR/${plat}-${label}"
  mkdir -p "$target_out"

  local pair_url
  pair_url="$(mint_pair_url "$sync_base")"

  # Android debug builds read METRO_HOST as the debug_http_host launch extra
  # (plugins/withDebugMetroHost.js), so clearState does not lose the Metro host.
  local -a metro_args=()
  if [ "$plat" = android ] && [ -n "$METRO_HOST" ]; then
    metro_args=(-e "METRO_HOST=$METRO_HOST")
  fi

  echo "==> Running phone E2E flows on $plat ($label / $udid)"
  maestro --udid "$udid" test \
    --format junit --output "$target_out/smoke.xml" \
    -e "APP_ID=$app_id" \
    ${metro_args[@]+"${metro_args[@]}"} \
    "$MAESTRO_DIR/highlight-smoke.yaml" \
    "$MAESTRO_DIR/playback.yaml" \
    "$MAESTRO_DIR/notebook-smoke.yaml" \
    "$MAESTRO_DIR/sync-smoke.yaml" \
    "$MAESTRO_DIR/highlight-colors-reopen.yaml"

  maestro --udid "$udid" test \
    --format junit --output "$target_out/pair.xml" \
    -e "APP_ID=$app_id" \
    ${metro_args[@]+"${metro_args[@]}"} \
    -e "PAIR_URL=$pair_url" \
    "$MAESTRO_DIR/pair-qr-deeplink.yaml"

  while IFS=$'\t' read -r book_id book_title expected_pos; do
    [ -n "$book_id" ] || continue
    maestro --udid "$udid" test \
      --format junit --output "$target_out/corpus-${book_id}.xml" \
      -e "APP_ID=$app_id" \
      ${metro_args[@]+"${metro_args[@]}"} \
      -e "BOOK_TITLE=$book_title" \
      -e "EXPECTED_POSITION=$expected_pos" \
      "$MAESTRO_DIR/corpus-open.yaml"
  done < <(list_phone_corpus_cases)

  # Offline edit -> reconnect flow using fake-sync-server fault injection.
  curl -sf -X POST "http://127.0.0.1:${FAKE_PORT}/_admin/faults" \
    -H "content-type: application/json" -d '{"offline":true}' >/dev/null
  maestro --udid "$udid" test \
    --format junit --output "$target_out/offline-edit.xml" \
    -e "APP_ID=$app_id" \
    ${metro_args[@]+"${metro_args[@]}"} \
    -e "OFFLINE_PHASE=edit" \
    "$MAESTRO_DIR/offline-edit-reconnect.yaml"
  curl -sf -X POST "http://127.0.0.1:${FAKE_PORT}/_admin/reset" >/dev/null
  maestro --udid "$udid" test \
    --format junit --output "$target_out/offline-reconnect.xml" \
    -e "APP_ID=$app_id" \
    ${metro_args[@]+"${metro_args[@]}"} \
    -e "OFFLINE_PHASE=reconnect" \
    "$MAESTRO_DIR/offline-edit-reconnect.yaml"
}

run_android() {
  require_cmd adb "install Android platform-tools"
  if [ "$USE_DEVICES" = 1 ]; then
    local serials
    serials="$(adb devices | awk 'NR>1 && $2=="device" && $1 !~ /^emulator-/ {print $1}')"
    if [ -z "$serials" ]; then
      echo "FAIL: --devices requested for Android, but no physical USB Android devices are connected (paid device farms are disallowed per spec §14 Q1)" >&2
      exit 1
    fi
    while IFS= read -r serial; do
      [ -n "$serial" ] || continue
      if [ -n "$ANDROID_APK" ]; then
        [ -f "$ANDROID_APK" ] || { echo "FAIL: --android-apk not found: $ANDROID_APK" >&2; exit 1; }
        adb -s "$serial" install -r "$ANDROID_APK"
      fi
      adb -s "$serial" reverse "tcp:${FAKE_PORT}" "tcp:${FAKE_PORT}"
      run_maestro_suite_for_target android "$serial" "com.reader" "http://127.0.0.1:${FAKE_PORT}/v1/reader" "device-${serial}"
    done <<< "$serials"
    return
  fi

  require_cmd emulator "install Android Emulator (arm64 system images)"
  IFS=',' read -r -a avd_list <<< "$ANDROID_AVDS"
  if [ "${#avd_list[@]}" -lt 2 ]; then
    echo "FAIL: spec §7.7 requires at least 2 Android screen sizes (--android-avds must name >= 2 AVDs)" >&2
    exit 1
  fi
  local available_avds
  available_avds="$(emulator -list-avds 2>/dev/null || true)"
  for avd in "${avd_list[@]}"; do
    if ! printf '%s\n' "$available_avds" | grep -Fxq "$avd"; then
      echo "FAIL: Android AVD '$avd' is not installed (available: ${available_avds:-none}). Create arm64 phone + tablet AVDs first." >&2
      exit 1
    fi
  done

  local port_num=5554
  for avd in "${avd_list[@]}"; do
    local serial="emulator-${port_num}"
    emulator -avd "$avd" -port "$port_num" -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect \
      >"$OUT_DIR/emulator-${avd}.log" 2>&1 &
    STARTED_EMULATORS+=("$!")
    adb -s "$serial" wait-for-device
    local booted=""
    local tries=0
    while [ "$booted" != "1" ] && [ "$tries" -lt 120 ]; do
      booted="$(adb -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)"
      sleep 1
      tries=$((tries + 1))
    done
    [ "$booted" = "1" ] || { echo "FAIL: Android emulator '$avd' ($serial) did not finish booting" >&2; exit 1; }
    if [ -n "$ANDROID_APK" ]; then
      [ -f "$ANDROID_APK" ] || { echo "FAIL: --android-apk not found: $ANDROID_APK" >&2; exit 1; }
      adb -s "$serial" install -r "$ANDROID_APK"
    fi
    run_maestro_suite_for_target android "$serial" "com.reader" "http://10.0.2.2:${FAKE_PORT}/v1/reader" "$avd"
    adb -s "$serial" emu kill >/dev/null 2>&1 || true
    port_num=$((port_num + 2))
  done
}

run_ios() {
  require_cmd xcrun "install Xcode command line tools"
  if [ "$USE_DEVICES" = 1 ]; then
    local devices
    devices="$(xcrun devicectl list devices 2>/dev/null | awk '/connected|available/ {print $0}' || true)"
    if [ -z "$devices" ]; then
      echo "FAIL: --devices requested for iOS, but no physical iPhone/iPad is connected (paid device farms are disallowed per spec §14 Q1)" >&2
      exit 1
    fi
    echo "FAIL: real iOS device automation requires a provisioned device UDID via READER_IOS_DEVICE_UDID" >&2
    [ -n "${READER_IOS_DEVICE_UDID:-}" ] || exit 1
    run_maestro_suite_for_target ios "$READER_IOS_DEVICE_UDID" "com.reader.Reader" "http://127.0.0.1:${FAKE_PORT}/v1/reader" "device"
    return
  fi

  IFS=',' read -r -a sim_list <<< "$IOS_SIMS"
  if [ "${#sim_list[@]}" -lt 2 ]; then
    echo "FAIL: spec §7.7 requires at least 2 iOS screen sizes (--ios-sims must name >= 2 Simulators)" >&2
    exit 1
  fi

  for sim in "${sim_list[@]}"; do
    local udid
    udid="$(python3 - "$sim" <<'PY'
import json, subprocess, sys
want = sys.argv[1].strip()
data = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "--json"]))
for runtime, devs in data.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    for d in devs:
        if d.get("udid") == want or d.get("name") == want:
            print(d["udid"])
            sys.exit(0)
sys.exit(1)
PY
    )" || {
      echo "FAIL: iOS Simulator '$sim' not found in 'xcrun simctl list devices available'" >&2
      exit 1
    }
    xcrun simctl boot "$udid" 2>/dev/null || true
    xcrun simctl bootstatus "$udid" -b
    if [ -n "$IOS_APP" ]; then
      [ -d "$IOS_APP" ] || { echo "FAIL: --ios-app bundle not found: $IOS_APP" >&2; exit 1; }
      xcrun simctl install "$udid" "$IOS_APP"
    fi
    local safe_label
    safe_label="$(printf '%s' "$sim" | tr ' /()' '----')"
    run_maestro_suite_for_target ios "$udid" "com.reader.Reader" "http://127.0.0.1:${FAKE_PORT}/v1/reader" "$safe_label"
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
  done
}

start_fake_server

if [ "$PLATFORM" = "android" ] || [ "$PLATFORM" = "both" ]; then
  run_android
fi
if [ "$PLATFORM" = "ios" ] || [ "$PLATFORM" = "both" ]; then
  run_ios
fi

echo "PASS: phone-e2e completed cleanly (artifacts in $OUT_DIR)"
