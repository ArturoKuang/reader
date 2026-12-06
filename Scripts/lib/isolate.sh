#!/bin/bash
# isolate.sh: shared isolation for every scripted launch of Reader (testing spec §4).
#
# Source it, then:
#   reader_iso_init <label>            make one scratch tree and a unique bundle id
#   reader_iso_build_args              print the xcodebuild settings that bake in that bundle id
#   reader_iso_copy_books <src>...     copy books into $READER_ISO_BOOKS and record their hashes
#   reader_iso_launch <app> [args...]  start the app's binary inside the scratch tree
#   reader_iso_stop                    stop the launched app (only if its argv has the scratch path)
#   reader_iso_finish <status>         verify book hashes, clean up, keep evidence on failure
#
# Everything the app can write lands under one folder: $READER_ISO_SCRATCH. The launch gets its
# own HOME, CFFIXED_USER_HOME, READER_QA_ROOT/SUPPORT/CACHES, TMPDIR, and
# -ApplePersistenceIgnoreState YES. Nothing here opens, focuses, or signals the user's Reader:
# no `open -a`, no `open reader://`, no pkill, and a process is signalled only when its command
# line contains the scratch path.
#
# Scratch lives under $READER_QA_TMP_ROOT (default /private/tmp). Keep it on the internal disk:
# GUI app writes to external volumes have stalled.
# Works with macOS's bash 3.2.

READER_ISO_SCRATCH=""
READER_ISO_BUNDLE_ID=""
READER_ISO_PID=""
READER_ISO_LOG=""
READER_ISO_KEEP="${READER_ISO_KEEP:-0}"

reader_iso_init() {
  local label="${1:-run}" stamp root
  stamp="$(date +%Y%m%d-%H%M%S)-$$"
  root="${READER_QA_TMP_ROOT:-/private/tmp}"
  READER_ISO_SCRATCH="$(mktemp -d "${root%/}/reader-${label}-${stamp}-XXXX")" || return 1
  # Resolve symlinks (/tmp -> /private/tmp) so argv and path checks compare the real path.
  READER_ISO_SCRATCH="$(cd "$READER_ISO_SCRATCH" && pwd -P)"
  READER_ISO_BUNDLE_ID="com.reader.Reader.${label}.${stamp//[^A-Za-z0-9]/-}"
  READER_ISO_HOME="$READER_ISO_SCRATCH/home"
  READER_ISO_SUPPORT="$READER_ISO_SCRATCH/support"
  READER_ISO_CACHES="$READER_ISO_SCRATCH/caches"
  READER_ISO_TMP="$READER_ISO_SCRATCH/tmp"
  READER_ISO_BOOKS="$READER_ISO_SCRATCH/books"
  READER_ISO_LOG="$READER_ISO_SCRATCH/app.log"
  READER_ISO_HASHES="$READER_ISO_SCRATCH/books.sha256"
  mkdir -p "$READER_ISO_HOME" "$READER_ISO_SUPPORT" "$READER_ISO_CACHES" "$READER_ISO_TMP" "$READER_ISO_BOOKS"
  : >"$READER_ISO_HASHES"
  export READER_ISO_SCRATCH READER_ISO_BUNDLE_ID READER_ISO_HOME READER_ISO_SUPPORT \
    READER_ISO_CACHES READER_ISO_TMP READER_ISO_BOOKS READER_ISO_LOG READER_ISO_HASHES
}

# Settings to pass to xcodebuild so the built app carries the unique bundle id.
reader_iso_build_args() {
  printf '%s\n' "PRODUCT_BUNDLE_IDENTIFIER=$READER_ISO_BUNDLE_ID" "CODE_SIGN_IDENTITY=-"
}

# Copy books into the scratch tree and record their SHA-256 so reader_iso_finish can prove the
# app never changed a book's bytes.
reader_iso_copy_books() {
  local src name
  for src in "$@"; do
    name="$(basename "$src")"
    cp -R "$src" "$READER_ISO_BOOKS/$name" || return 1
    reader_iso_track_book "$READER_ISO_BOOKS/$name" || return 1
  done
}

# Record the hash of a book that is already inside the scratch tree.
reader_iso_track_book() {
  (cd "$(dirname "$1")" && shasum -a 256 "$(pwd -P)/$(basename "$1")") >>"$READER_ISO_HASHES"
}

reader_iso_verify_books() {
  [ -s "$READER_ISO_HASHES" ] || return 0
  if ! shasum -a 256 -c --quiet "$READER_ISO_HASHES" >&2; then
    echo "error: a test book changed during the run (hashes in $READER_ISO_HASHES)" >&2
    return 1
  fi
}

# Launch the app's executable with full isolation. Extra environment can be passed by the
# caller as `VAR=value reader_iso_launch …` or exported beforehand.
reader_iso_launch() {
  local app="$1"; shift
  local bin="$app/Contents/MacOS/Reader"
  case "$app" in
    "$READER_ISO_SCRATCH"/*) ;;
    *)
      # Run a copy inside the scratch tree so the argv always carries the scratch path.
      rm -rf "$READER_ISO_SCRATCH/Reader.app"
      cp -R "$app" "$READER_ISO_SCRATCH/Reader.app" || return 1
      bin="$READER_ISO_SCRATCH/Reader.app/Contents/MacOS/Reader" ;;
  esac
  [ -x "$bin" ] || { echo "error: no executable at $bin" >&2; return 1; }
  HOME="$READER_ISO_HOME" \
  CFFIXED_USER_HOME="$READER_ISO_HOME" \
  READER_QA_ROOT="$READER_ISO_SCRATCH" \
  READER_QA_SUPPORT="$READER_ISO_SUPPORT" \
  READER_QA_CACHES="$READER_ISO_CACHES" \
  TMPDIR="$READER_ISO_TMP/" \
    "$bin" -ApplePersistenceIgnoreState YES "$@" >>"$READER_ISO_LOG" 2>&1 &
  READER_ISO_PID=$!
  disown "$READER_ISO_PID" 2>/dev/null || true
  if ! reader_iso_owns "$READER_ISO_PID"; then
    echo "error: PID $READER_ISO_PID is not the scratch Reader" >&2
    READER_ISO_PID=""
    return 1
  fi
}

# True when the PID is alive and its command line contains this run's scratch path.
reader_iso_owns() {
  local cmd
  [ -n "${1:-}" ] || return 1
  cmd="$(ps -p "$1" -o command= 2>/dev/null || true)"
  case "$cmd" in *"$READER_ISO_SCRATCH"*) return 0 ;; esac
  return 1
}

reader_iso_signal() {
  local pid="$1" sig="${2:-TERM}"
  reader_iso_owns "$pid" || return 0
  kill "-$sig" "$pid" 2>/dev/null || true
}

reader_iso_stop() {
  local pid="${READER_ISO_PID:-}" waited=0
  [ -n "$pid" ] || return 0
  if reader_iso_owns "$pid"; then
    reader_iso_signal "$pid" TERM
    while kill -0 "$pid" 2>/dev/null && [ $waited -lt 40 ]; do
      sleep 0.25
      waited=$((waited + 1))
    done
    reader_iso_owns "$pid" && reader_iso_signal "$pid" KILL
  fi
  READER_ISO_PID=""
}

# Remove what macOS writes outside CFFIXED_USER_HOME for the unique bundle id.
reader_iso_clean_bundle_state() {
  local real_home
  [ -n "${READER_ISO_BUNDLE_ID:-}" ] || return 0
  real_home="$(dscl . -read "/Users/$(id -un)" NFSHomeDirectory 2>/dev/null | awk '{print $2}')"
  real_home="${real_home:-$HOME}"
  defaults delete "$READER_ISO_BUNDLE_ID" >/dev/null 2>&1 || true
  rm -f "$real_home/Library/Preferences/${READER_ISO_BUNDLE_ID}.plist" \
    "$real_home/Library/Preferences/${READER_ISO_BUNDLE_ID}.plist.lockfile"
  rm -rf "$real_home/Library/Saved Application State/${READER_ISO_BUNDLE_ID}.savedState" \
    "$real_home/Library/Caches/${READER_ISO_BUNDLE_ID}" \
    "$real_home/Library/HTTPStorages/${READER_ISO_BUNDLE_ID}"
}

# Stop the app, check the books, and clean up. Returns the final status: non-zero if the run
# failed or a book changed. On failure the scratch tree stays as evidence.
reader_iso_finish() {
  local status="${1:-0}"
  reader_iso_stop
  [ -n "$READER_ISO_SCRATCH" ] || return "$status"
  reader_iso_verify_books || status=1
  reader_iso_clean_bundle_state
  # Launching the scratch copy registered it with LaunchServices; deleting the folder does not
  # remove that record, and stale records slow every later cold launch on the machine.
  if [ -d "$READER_ISO_SCRATCH/Reader.app" ]; then
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
      -u "$READER_ISO_SCRATCH/Reader.app" >/dev/null 2>&1 || true
  fi
  if [ "$status" -ne 0 ] || [ "$READER_ISO_KEEP" = 1 ]; then
    echo "evidence kept in $READER_ISO_SCRATCH" >&2
  else
    rm -rf "$READER_ISO_SCRATCH"
  fi
  return "$status"
}
