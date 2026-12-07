#!/usr/bin/env bash
# Re-vendors the pinned Mermaid bundle Reader serves offline at reader-asset://bundle/mermaid.min.js.
# Usage: Scripts/update-mermaid.sh <version> <npm sha512 integrity>
# Then update the pinned SHA-256 in App/Reader/BundledAssetSchemeHandler.swift (the script prints it).
set -euo pipefail

VERSION="${1:?usage: update-mermaid.sh <version> <sha512-integrity>}"
INTEGRITY="${2:?usage: update-mermaid.sh <version> <sha512-integrity>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/App/Reader/Resources/Mermaid"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

(cd "$WORK" && npm pack "mermaid@$VERSION" --silent --cache "$WORK/npm-cache" >/dev/null)
TARBALL="$WORK/mermaid-$VERSION.tgz"
ACTUAL="sha512-$(openssl dgst -sha512 -binary "$TARBALL" | base64)"
if [[ "$ACTUAL" != "$INTEGRITY" ]]; then
  echo "integrity mismatch: expected $INTEGRITY, got $ACTUAL" >&2
  exit 1
fi
mkdir -p "$WORK/x"
tar -xzf "$TARBALL" -C "$WORK/x" package/dist/mermaid.min.js package/LICENSE
gzip -n -9 -c "$WORK/x/package/dist/mermaid.min.js" > "$DEST/mermaid.min.js.gz"
cp "$WORK/x/package/LICENSE" "$DEST/LICENSE.txt"
echo "mermaid $VERSION vendored (gzipped); SHA-256 $(shasum -a 256 "$WORK/x/package/dist/mermaid.min.js" | cut -d' ' -f1)"
