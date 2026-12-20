#!/usr/bin/env bash
# Package a release Android APK for Reader with embedded build metadata.
#
# Signing:
#   Provide READER_ANDROID_KEYSTORE_FILE, READER_ANDROID_KEYSTORE_PASSWORD,
#   READER_ANDROID_KEY_ALIAS, and READER_ANDROID_KEY_PASSWORD for release signing.
#   Set READER_REQUIRE_RELEASE_SIGNING=1 (used in CI) to fail closed if unset.
set -euo pipefail

repo_root="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
mobile_dir="$repo_root/apps/mobile"
cd "$repo_root"

channel="${READER_CHANNEL:-dev}"
build_number="${READER_BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
commit_sha="${READER_COMMIT_SHA:-$(git rev-parse HEAD 2>/dev/null || echo dev)}"
short_sha="$(printf '%s' "$commit_sha" | cut -c1-7)"
built_at="${READER_BUILT_AT:-$(date -u +"%Y-%m-%dT%H:%M:%SZ")}"
base_version="${READER_BASE_VERSION:-$(node -e 'console.log(require("./apps/mobile/app.json").expo.version || "1.0.0")')}"
if [ "$channel" = "main" ] && [ "$commit_sha" != "dev" ]; then
  version="${READER_VERSION:-${base_version}-main.${build_number}+${short_sha}}"
else
  version="${READER_VERSION:-${base_version} (dev)}"
fi
out_dir="${READER_DIST_DIR:-$repo_root/dist/mobile}"
require_release_signing="${READER_REQUIRE_RELEASE_SIGNING:-0}"
if [ "$channel" = main ]; then require_release_signing=1; fi
prebuild_clean="${READER_ANDROID_PREBUILD_CLEAN:-0}"

if ! command -v node >/dev/null 2>&1; then
  echo "error: node is required to package the Android APK" >&2
  exit 1
fi

if [ ! -d "$mobile_dir/node_modules" ]; then
  echo "error: run 'npm ci --prefix apps/mobile' first" >&2
  exit 1
fi

has_release_signing=0
if [ -n "${READER_ANDROID_KEYSTORE_FILE:-}" ] \
  && [ -n "${READER_ANDROID_KEYSTORE_PASSWORD:-}" ] \
  && [ -n "${READER_ANDROID_KEY_ALIAS:-}" ] \
  && [ -n "${READER_ANDROID_KEY_PASSWORD:-}" ]; then
  if [ ! -f "$READER_ANDROID_KEYSTORE_FILE" ]; then
    echo "error: READER_ANDROID_KEYSTORE_FILE does not exist: $READER_ANDROID_KEYSTORE_FILE" >&2
    exit 1
  fi
  has_release_signing=1
fi

if [ "$require_release_signing" = "1" ] && [ "$has_release_signing" != "1" ]; then
  cat >&2 <<'EOF'
error: Android release signing is required (READER_REQUIRE_RELEASE_SIGNING=1) but keystore env vars are missing.
Configure READER_ANDROID_KEYSTORE_FILE (or GitHub secret READER_ANDROID_KEYSTORE_BASE64 / var READER_ANDROID_KEYSTORE_PATH),
READER_ANDROID_KEYSTORE_PASSWORD, READER_ANDROID_KEY_ALIAS, and READER_ANDROID_KEY_PASSWORD.
EOF
  exit 1
fi

if [ "$has_release_signing" = 1 ]; then
  # Gradle resolves relative paths from android/app, not the caller's directory.
  READER_ANDROID_KEYSTORE_FILE="$(cd "$(dirname "$READER_ANDROID_KEYSTORE_FILE")" && pwd)/$(basename "$READER_ANDROID_KEYSTORE_FILE")"
  export READER_ANDROID_KEYSTORE_FILE
fi

cd "$mobile_dir"

# Ensure vendored PDF.js / foliate-js assets exist before bundling.
if [ -f "scripts/sync-vendor.mjs" ]; then
  node scripts/sync-vendor.mjs
fi

prebuild_args=(expo prebuild --platform android --no-install)
if [ "$prebuild_clean" = "1" ] || [ ! -d "$mobile_dir/android" ]; then
  prebuild_args+=(--clean)
fi
npx "${prebuild_args[@]}"

export READER_CHANNEL="$channel"
export READER_BUILD_NUMBER="$build_number"
export READER_COMMIT_SHA="$commit_sha"
export READER_BUILT_AT="$built_at"
export READER_BASE_VERSION="$base_version"
export READER_VERSION="$version"

cd "$mobile_dir/android"
chmod +x ./gradlew
./gradlew --no-daemon assembleRelease \
  -PreaderChannel="$channel" \
  -PreaderBuildNumber="$build_number" \
  -PreaderCommitSha="$commit_sha" \
  -PreaderBuiltAt="$built_at" \
  -PreaderBaseVersion="$base_version" \
  -PreaderVersion="$version"

built_apk="$mobile_dir/android/app/build/outputs/apk/release/app-release.apk"
if [ ! -f "$built_apk" ]; then
  echo "error: expected built APK at $built_apk" >&2
  exit 1
fi

if [ "$has_release_signing" = 1 ]; then
  "$repo_root/Scripts/ci/verify-android-release.sh" "$built_apk" "$build_number"
fi

mkdir -p "$out_dir"
out_apk="$out_dir/Reader-android-${short_sha}.apk"
cp -f "$built_apk" "$out_apk"
sha256="$(shasum -a 256 "$out_apk" | awk '{print $1}')"
size="$(wc -c < "$out_apk" | tr -d ' ')"

echo "Packaged $out_apk ($version)"
echo "Signing: $([ "$has_release_signing" = "1" ] && echo release || echo debug)"
echo "SHA-256: $sha256"
echo "Size: $size bytes"
