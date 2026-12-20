#!/bin/bash
# Check the final package, including the actual signer selected by Gradle.
set -euo pipefail
apk="${1:?Expected APK path}"
build="${2:?Expected version code}"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
tools="${READER_ANDROID_BUILD_TOOLS:-}"
if [[ -z "$tools" ]]; then
  for dir in "${sdk:?Set ANDROID_HOME}"/build-tools/*; do
    if [[ -x "$dir/apksigner" && -x "$dir/aapt" ]]; then tools="$dir"; fi
  done
fi
[[ -x "$tools/apksigner" && -x "$tools/aapt" ]] || { echo 'Missing Android SDK build tools' >&2; exit 1; }

badging="$("$tools/aapt" dump badging "$apk")"
if [[ "$badging" != "package: name='com.reader' versionCode='$build' "* || "$badging" == *application-debuggable* ]]; then
  echo 'Unexpected package name, version code or debuggable flag' >&2
  exit 1
fi
certs="$("$tools/apksigner" verify --print-certs "$apk")"
# Build Tools 37 prints "V2 Signer:" where older versions print "Signer #1".
actual="$(awk '/^(V[0-9.]+ Signer:|Signer #[0-9]+) certificate SHA-256 digest:/ {print $NF}' <<< "$certs" | sort -u)"
expected="$(keytool -exportcert -keystore "$READER_ANDROID_KEYSTORE_FILE" -alias "$READER_ANDROID_KEY_ALIAS" \
  -storepass:env READER_ANDROID_KEYSTORE_PASSWORD | shasum -a 256 | awk '{print $1}')"
if [[ -z "$actual" || "$actual" != "$expected" || "$certs" == *'CN=Android Debug'* ]]; then
  echo 'Refusing to publish a debug APK or an unexpected signing certificate' >&2
  exit 1
fi
if [[ -n "${READER_ANDROID_CERT_SHA256:-}" && "$actual" != "$READER_ANDROID_CERT_SHA256" ]]; then
  echo 'The APK signer does not match the configured release certificate fingerprint' >&2
  exit 1
fi
echo "Verified com.reader build $build with certificate SHA-256 $actual"
