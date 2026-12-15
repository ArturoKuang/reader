#!/usr/bin/env python3
"""Generate Swift and TypeScript design tokens from spec/tokens.json.

Usage:
  python3 Scripts/gen-tokens.py          # write generated files
  python3 Scripts/gen-tokens.py --check  # fail if generated files are stale
"""

from __future__ import annotations

import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TOKENS_JSON = ROOT / "spec" / "tokens.json"
SWIFT_OUT = ROOT / "Packages" / "ReaderCore" / "Sources" / "ReaderModels" / "Tokens.generated.swift"
TS_OUT = ROOT / "apps" / "mobile" / "src" / "contract" / "tokens.generated.ts"


def swift_str(value: str) -> str:
    return json.dumps(value, ensure_ascii=False)


def strip_hash(hex_color: str) -> str:
    return hex_color.lstrip("#").upper()


def render_swift(data: dict) -> str:
    hl = data["highlight"]
    palette = hl["palette"]
    bare_hex = ", ".join(swift_str(strip_hash(item["hex"])) for item in palette)
    sync = data["syncStatus"]
    priority = ", ".join(swift_str(item) for item in sync["$priority"])
    animates = "true" if sync["syncing"].get("animate") else "false"

    return "\n".join([
        "// Generated from spec/tokens.json by Scripts/gen-tokens.py. Do not edit by hand.",
        "import Foundation",
        "",
        "public enum SharedTokens {",
        f"    public static let version = {int(data['version'])}",
        "",
        "    public enum Highlight {",
        f"        public static let opacity: Double = {hl['opacity']}",
        f"        public static let defaultID: Int = {int(hl['default'])}",
        f"        public static let hex: [String] = [{bare_hex}]",
        "    }",
        "",
        "    public enum SyncStatus {",
        f"        public static let priority: [String] = [{priority}]",
        f"        public static let syncedDotHex = {swift_str(strip_hash(sync['synced']['dot']))}",
        f"        public static let syncedLabel = {swift_str(sync['synced']['label'])}",
        f"        public static let syncingDotHex = {swift_str(strip_hash(sync['syncing']['dot']))}",
        f"        public static let syncingLabel = {swift_str(sync['syncing']['label'])}",
        f"        public static let syncingAnimates = {animates}",
        f"        public static let offlineDotHex = {swift_str(strip_hash(sync['offline']['dot']))}",
        f"        public static let offlineLabel = {swift_str(sync['offline']['label'])}",
        f"        public static let conflictDotHex = {swift_str(strip_hash(sync['conflict']['dot']))}",
        f"        public static let conflictLabel = {swift_str(sync['conflict']['label'])}",
        f"        public static let errorDotHex = {swift_str(strip_hash(sync['error']['dot']))}",
        f"        public static let errorLabel = {swift_str(sync['error']['label'])}",
        f"        public static let errorAction = {swift_str(sync['error']['action'])}",
        f"        public static let storageFullDotHex = {swift_str(strip_hash(sync['storageFull']['dot']))}",
        f"        public static let storageFullLabel = {swift_str(sync['storageFull']['label'])}",
        f"        public static let storageFullDetail = {swift_str(sync['storageFull']['detail'])}",
        f"        public static let storageFullAction = {swift_str(sync['storageFull']['action'])}",
        f"        public static let storageFullBookBadge = {swift_str(sync['storageFull']['bookBadge'])}",
        "    }",
        "}",
        "",
    ])


def render_ts(data: dict) -> str:
    hl = data["highlight"]
    palette = hl["palette"]
    sync = data["syncStatus"]
    radius = data["radius"]
    type_scale = data["type"]

    palette_lines = [
        f'  {{ id: {int(item["id"])}, hex: {json.dumps(item["hex"], ensure_ascii=False)} }},'
        for item in palette
    ]
    hex_lines = [
        f'  {json.dumps(strip_hash(item["hex"]), ensure_ascii=False)},'
        for item in palette
    ]
    type_lines = []
    for key, spec in type_scale.items():
        if key.startswith("$"):
            continue
        type_lines.append(
            f'  {key}: {{ size: {spec["size"]}, weight: {json.dumps(str(spec["weight"]))} as const, lineHeight: {spec["lineHeight"]} }},'
        )
    space_values = ", ".join(str(x) for x in data["space"])

    return "\n".join([
        "// Generated from spec/tokens.json by Scripts/gen-tokens.py. Do not edit by hand.",
        "",
        f"export const SHARED_TOKENS_VERSION = {int(data['version'])} as const;",
        f"export const SHARED_HIGHLIGHT_OPACITY = {hl['opacity']} as const;",
        f"export const SHARED_HIGHLIGHT_DEFAULT = {int(hl['default'])} as const;",
        "",
        "export const SHARED_HIGHLIGHT_PALETTE = [",
        *palette_lines,
        "] as const;",
        "",
        "export const SHARED_HIGHLIGHT_HEX = [",
        *hex_lines,
        "] as const;",
        "",
        "export const SHARED_SYNC_STATUS = {",
        f'  synced: {{ dot: {json.dumps(sync["synced"]["dot"])}, label: {json.dumps(sync["synced"]["label"], ensure_ascii=False)} }},',
        f'  syncing: {{ dot: {json.dumps(sync["syncing"]["dot"])}, label: {json.dumps(sync["syncing"]["label"], ensure_ascii=False)} }},',
        f'  offline: {{ dot: {json.dumps(sync["offline"]["dot"])}, label: {json.dumps(sync["offline"]["label"], ensure_ascii=False)} }},',
        f'  conflict: {{ dot: {json.dumps(sync["conflict"]["dot"])}, label: {json.dumps(sync["conflict"]["label"], ensure_ascii=False)} }},',
        f'  error: {{ dot: {json.dumps(sync["error"]["dot"])}, label: {json.dumps(sync["error"]["label"], ensure_ascii=False)}, action: {json.dumps(sync["error"]["action"], ensure_ascii=False)} }},',
        "  storageFull: {",
        f'    dot: {json.dumps(sync["storageFull"]["dot"])},',
        f'    label: {json.dumps(sync["storageFull"]["label"], ensure_ascii=False)},',
        f'    detail: {json.dumps(sync["storageFull"]["detail"], ensure_ascii=False)},',
        f'    action: {json.dumps(sync["storageFull"]["action"], ensure_ascii=False)},',
        f'    bookBadge: {json.dumps(sync["storageFull"]["bookBadge"], ensure_ascii=False)},',
        "  },",
        "} as const;",
        "",
        f"export const SHARED_SPACE = [{space_values}] as const;",
        f"export const SHARED_RADIUS = {{ chip: {radius['chip']}, card: {radius['card']}, sheet: {radius['sheet']}, highlightBar: {radius['highlightBar']} }} as const;",
        "export const SHARED_TYPE = {",
        *type_lines,
        "} as const;",
        f"export const SHARED_TOUCH_TARGET_MIN = {data['touchTarget']['min']} as const;",
        "",
    ])


def main() -> int:
    check_mode = "--check" in sys.argv[1:]
    data = json.loads(TOKENS_JSON.read_text(encoding="utf-8"))
    outputs = [
        (SWIFT_OUT, render_swift(data)),
        (TS_OUT, render_ts(data)),
    ]
    stale = []
    for path, expected in outputs:
        current = path.read_text(encoding="utf-8") if path.is_file() else None
        if check_mode:
            if current != expected:
                stale.append(path.relative_to(ROOT))
        else:
            if current != expected:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(expected, encoding="utf-8")
                print(f"wrote {path.relative_to(ROOT)}")
    if stale:
        for rel in stale:
            print(f"stale generated token file: {rel} (run: python3 Scripts/gen-tokens.py)", file=sys.stderr)
        return 1
    if check_mode:
        print("tokens codegen ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
