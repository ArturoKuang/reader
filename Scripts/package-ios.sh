#!/bin/bash
# Archive a Release build for iPhone and iPad. Only --testflight uploads to Apple.
set -euo pipefail
mode="${1:---verify}"
case "$mode" in
  --verify) ;;
  --testflight)
    : "${READER_IOS_TEAM_ID:?Missing Apple Developer team ID}"
    : "${READER_ASC_KEY_ID:?Missing App Store Connect API key ID}"
    : "${READER_ASC_ISSUER_ID:?Missing App Store Connect issuer ID}"
    : "${READER_ASC_PRIVATE_KEY:?Missing App Store Connect private key}"
    ;;
  *) echo "Usage: $0 [--verify|--testflight]" >&2; exit 2 ;;
esac

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root/apps/mobile"
export READER_CHANNEL=main
READER_COMMIT_SHA="$(git rev-parse HEAD)"
READER_IOS_BUILD_NUMBER="$(git rev-list --count HEAD)"
READER_BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
version="$(node -p 'require("./app.json").expo.version')"
export READER_COMMIT_SHA READER_IOS_BUILD_NUMBER READER_BUILT_AT
export READER_VERSION="$version-main.$READER_IOS_BUILD_NUMBER+${READER_COMMIT_SHA:0:7}"
export EXPO_PUBLIC_READER_IOS_BUILD_NUMBER="$READER_IOS_BUILD_NUMBER"
export EXPO_PUBLIC_READER_IOS_COMMIT="$READER_COMMIT_SHA"
export CI=true

# Keep API credentials out of Expo, CocoaPods and the bundled JavaScript.
private_key="${READER_ASC_PRIVATE_KEY:-}"
unset READER_ASC_PRIVATE_KEY
out="${READER_IOS_BUILD_DIR:-$root/build/ios-release}"
mkdir -p "$out"
archive="$out/Reader.xcarchive"
./node_modules/.bin/expo prebuild --platform ios --no-install
(cd ios && pod install)

auth=()
signing=(CODE_SIGNING_ALLOWED=NO)
if [[ "$mode" == --testflight ]]; then
  key="$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/reader-asc.XXXXXX")"
  trap 'rm -f "$key"' EXIT
  printf '%s\n' "$private_key" > "$key"
  unset private_key
  auth=(-allowProvisioningUpdates -authenticationKeyPath "$key"
        -authenticationKeyID "$READER_ASC_KEY_ID" -authenticationKeyIssuerID "$READER_ASC_ISSUER_ID")
  signing=(CODE_SIGN_STYLE=Automatic "DEVELOPMENT_TEAM=$READER_IOS_TEAM_ID" "${auth[@]}")
fi

xcodebuild -workspace ios/Reader.xcworkspace -scheme Reader -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$archive" -derivedDataPath "$out/DerivedData" \
  "${signing[@]}" -quiet archive
app="$archive/Products/Applications/Reader.app"
[[ -s "$app/main.jsbundle" ]] || { echo "Missing iOS JavaScript bundle" >&2; exit 1; }
python3 - "$app/Info.plist" <<'PY'
import os, plistlib, sys
with open(sys.argv[1], 'rb') as stream:
    info = plistlib.load(stream)
for key, value in {'CFBundleIdentifier': 'com.reader.Reader',
                   'CFBundleVersion': os.environ['READER_IOS_BUILD_NUMBER'],
                   'ReaderCommitSHA': os.environ['READER_COMMIT_SHA'],
                   'ReaderVersion': os.environ['READER_VERSION']}.items():
    if info.get(key) != value:
        raise SystemExit(f'Unexpected {key} in iOS archive')
if not {1, 2}.issubset(info['UIDeviceFamily']):
    raise SystemExit('Archive must support iPhone and iPad')
PY
echo "Verified iPhone and iPad archive $READER_VERSION"
if [[ "$mode" == --testflight ]]; then
  python3 - "$out/ExportOptions.plist" <<'PY'
import os, plistlib, sys
with open(sys.argv[1], 'wb') as stream:
    plistlib.dump(dict(method='app-store-connect', destination='upload', signingStyle='automatic',
                       teamID=os.environ['READER_IOS_TEAM_ID'], manageAppVersionAndBuildNumber=False,
                       testFlightInternalTestingOnly=True), stream)
PY
  xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/export" \
    -exportOptionsPlist "$out/ExportOptions.plist" "${auth[@]}"
fi
