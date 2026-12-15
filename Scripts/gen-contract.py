#!/usr/bin/env python3
"""Generate Swift and TypeScript sync contract types from docs/sync-design/tools/make_schemas.py.

Usage:
  python3 Scripts/gen-contract.py          # write generated files
  python3 Scripts/gen-contract.py --check  # fail if generated files are stale
"""

from __future__ import annotations

import json
import pathlib
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAKE_SCHEMAS = ROOT / "docs" / "sync-design" / "tools" / "make_schemas.py"
SWIFT_OUT = ROOT / "Packages" / "ReaderSync" / "Sources" / "ReaderSync" / "Contract.generated.swift"
TS_OUT = ROOT / "apps" / "mobile" / "src" / "contract" / "schema.generated.ts"


def load_schemas() -> dict[str, dict]:
    with tempfile.TemporaryDirectory(prefix="reader-contract-gen-") as tmp:
        subprocess.run(
            [sys.executable, "-I", str(MAKE_SCHEMAS), tmp],
            check=True,
            stdout=subprocess.DEVNULL,
        )
        schemas: dict[str, dict] = {}
        for path in sorted(pathlib.Path(tmp).glob("*.schema.json")):
            name = path.name[: -len(".schema.json")]
            schemas[name] = json.loads(path.read_text(encoding="utf-8"))
        return schemas


def swift_set_literal(values: list[str]) -> str:
    if not values:
        return "[]"
    return "[" + ", ".join(json.dumps(v) for v in sorted(values)) + "]"


def ts_prop_type(prop: dict, nullable_ok: bool = False) -> str:
    if "$ref" in prop:
        ref = prop["$ref"]
        if ref.endswith("/recordId") or ref.endswith("/sha256") or ref.endswith("/fingerprint") or ref.endswith("/isoTime") or ref.endswith("/deviceId") or ref.endswith("/changeId") or ref.endswith("/quote") or ref.endswith("/context"):
            return "string"
        if ref.endswith("/page"):
            return "number"
        if ref.endswith("/cfi") or ref.endswith("/section"):
            return "string"
        if ref.endswith("/rects"):
            return "number[][]"
        if ref.endswith("/extras"):
            return "{ [key: string]: JsonValue }"
        if ref.endswith("/kind"):
            return "RecordKind"
    if "anyOf" in prop:
        non_null = [branch for branch in prop["anyOf"] if branch.get("type") != "null"]
        has_null = any(branch.get("type") == "null" for branch in prop["anyOf"])
        base = ts_prop_type(non_null[0]) if non_null else "JsonValue"
        return f"{base} | null" if (has_null and nullable_ok) else base
    if "enum" in prop:
        return " | ".join(json.dumps(v) for v in prop["enum"])
    if "const" in prop:
        return json.dumps(prop["const"])
    t = prop.get("type")
    if isinstance(t, list):
        non_null = [x for x in t if x != "null"]
        has_null = "null" in t
        base = ts_prop_type({**prop, "type": non_null[0]}) if non_null else "JsonValue"
        return f"{base} | null" if (has_null and nullable_ok) else base
    if t == "string":
        return "string"
    if t in ("integer", "number"):
        return "number"
    if t == "boolean":
        return "boolean"
    if t == "array":
        items = prop.get("items", {})
        return f"{ts_prop_type(items)}[]"
    if t == "object":
        return "JsonObject"
    return "JsonValue"


def render_swift(schemas: dict[str, dict]) -> str:
    kinds = schemas["common"]["$defs"]["kind"]["enum"]
    formats = schemas["book"]["properties"]["format"]["enum"]
    color_prop = schemas["highlight"]["properties"]["color"]
    color_min = int(color_prop["minimum"])
    color_max = int(color_prop["maximum"])

    kind_cases = ", ".join(kinds)
    format_cases = ", ".join(formats)

    req_cases = []
    allowed_cases = []
    for k in kinds:
        s = schemas[k]
        req_cases.append(f"        case .{k}: return {swift_set_literal(s.get('required', []))}")
        allowed_cases.append(f"        case .{k}: return {swift_set_literal(list(s.get('properties', {}).keys()))}")

    env = schemas["envelope"]
    conf = schemas["conflict"]

    return "\n".join([
        "// Generated from docs/sync-design/tools/make_schemas.py by Scripts/gen-contract.py. Do not edit by hand.",
        "import Foundation",
        "",
        "public enum RecordKind: String, Equatable, Hashable, Sendable, CaseIterable {",
        f"    case {kind_cases}",
        "}",
        "",
        "public enum SyncBookFormat: String, Equatable, Hashable, Sendable, CaseIterable {",
        f"    case {format_cases}",
        "}",
        "",
        "public struct PDFPoint: Equatable, Sendable {",
        "    public var x: Double",
        "    public var y: Double",
        "",
        "    public init(x: Double, y: Double) {",
        "        self.x = x",
        "        self.y = y",
        "    }",
        "}",
        "",
        "public enum SyncContractSchema {",
        f"    public static let highlightColorMin = {color_min}",
        f"    public static let highlightColorMax = {color_max}",
        f"    public static let envelopeRequiredKeys: Set<String> = {swift_set_literal(env.get('required', []))}",
        f"    public static let envelopeAllowedKeys: Set<String> = {swift_set_literal(list(env.get('properties', {}).keys()))}",
        f"    public static let conflictRequiredKeys: Set<String> = {swift_set_literal(conf.get('required', []))}",
        f"    public static let conflictAllowedKeys: Set<String> = {swift_set_literal(list(conf.get('properties', {}).keys()))}",
        "",
        "    public static func requiredKeys(for kind: RecordKind) -> Set<String> {",
        "        switch kind {",
        *req_cases,
        "        }",
        "    }",
        "",
        "    public static func allowedKeys(for kind: RecordKind) -> Set<String> {",
        "        switch kind {",
        *allowed_cases,
        "        }",
        "    }",
        "}",
        "",
    ])


def render_payload_interface(
    name: str,
    schema: dict,
    extends: list[str],
    skip_props: set[str],
    nullable_fields: set[str] | None = None,
    type_overrides: dict[str, str] | None = None,
) -> list[str]:
    nullable_fields = nullable_fields or set()
    type_overrides = type_overrides or {}
    required = set(schema.get("required", []))
    ext = f" extends {', '.join(extends)}" if extends else ""
    lines = [f"export interface {name}{ext} {{"]
    for key, prop in schema.get("properties", {}).items():
        if key in skip_props:
            continue
        opt = "" if key in required else "?"
        ts_type = type_overrides.get(key) or ts_prop_type(prop, nullable_ok=key in nullable_fields)
        lines.append(f"  {key}{opt}: {ts_type};")
    lines.append("}")
    return lines


def render_ts(schemas: dict[str, dict]) -> str:
    kinds = schemas["common"]["$defs"]["kind"]["enum"]
    formats = schemas["book"]["properties"]["format"]["enum"]
    anchor_keys = {"quote", "prefix", "suffix", "page", "cfi", "section"}

    kinds_ts = ", ".join(json.dumps(k) for k in kinds)
    formats_ts = ", ".join(json.dumps(f) for f in formats)

    loc_variants = schemas["position"]["properties"]["locator"]["oneOf"]
    loc_by_format = {v["properties"]["format"]["const"]: v for v in loc_variants}

    pdf_loc = loc_by_format["pdf"]
    epub_loc = loc_by_format["epub"]
    md_loc = loc_by_format["markdown"]

    book_file_schema = schemas["book"]["properties"]["files"]["items"]

    spec_lines = []
    for k in kinds:
        s = schemas[k]
        req = ", ".join(json.dumps(x) for x in sorted(s.get("required", [])))
        allowed = ", ".join(json.dumps(x) for x in sorted(s.get("properties", {}).keys()))
        spec_lines.append(f"  {k}: {{ required: [{req}], allowed: [{allowed}] }},")

    lines = [
        "// Generated from docs/sync-design/tools/make_schemas.py by Scripts/gen-contract.py. Do not edit by hand.",
        "",
        "export type JsonValue =",
        "  | null",
        "  | boolean",
        "  | number",
        "  | string",
        "  | JsonValue[]",
        "  | { [key: string]: JsonValue };",
        "",
        "export type JsonObject = { [key: string]: JsonValue };",
        "",
        f"export const RECORD_KINDS = [{kinds_ts}] as const;",
        "export type RecordKind = (typeof RECORD_KINDS)[number];",
        'export type ClientKind = Exclude<RecordKind, "book">;',
        "",
        f"export const KNOWN_BOOK_FORMATS = [{formats_ts}] as const;",
        "export type KnownBookFormat = (typeof KNOWN_BOOK_FORMATS)[number];",
        "",
        "export interface ExtrasCarrier {",
        "  extras: { [key: string]: JsonValue };",
        "}",
        "",
        "export interface PassageAnchor {",
        "  quote: string;",
        "  prefix: string;",
        "  suffix: string;",
        "  page?: number;",
        "  cfi?: string;",
        "  section?: string;",
        "}",
        "",
        *render_payload_interface("PdfPoint", pdf_loc["properties"]["point"], [], set()),
        "",
        *render_payload_interface("PdfLocator", pdf_loc, [], set(), type_overrides={"point": "PdfPoint"}),
        "",
        *render_payload_interface("EpubLocator", epub_loc, [], set()),
        "",
        *render_payload_interface("MarkdownLocator", md_loc, [], set()),
        "",
        "export type Locator = PdfLocator | EpubLocator | MarkdownLocator;",
        "",
        *render_payload_interface("HighlightPayload", schemas["highlight"], ["PassageAnchor", "ExtrasCarrier"], anchor_keys | {"extras"}, nullable_fields={"noteId"}),
        "",
        *render_payload_interface("NotePayload", schemas["note"], ["PassageAnchor", "ExtrasCarrier"], anchor_keys | {"extras"}, nullable_fields={"highlightId"}),
        "",
        *render_payload_interface("WordPayload", schemas["word"], ["ExtrasCarrier"], {"extras"}),
        "",
        *render_payload_interface("LookupPayload", schemas["lookup"], ["PassageAnchor", "ExtrasCarrier"], anchor_keys | {"extras"}),
        "",
        *render_payload_interface("BookFileWire", book_file_schema, [], set()),
        "",
        *render_payload_interface("BookPayload", schemas["book"], ["ExtrasCarrier"], {"extras"}, type_overrides={"format": "string", "files": "BookFileWire[]"}),
        "",
        *render_payload_interface("PositionPayload", schemas["position"], ["ExtrasCarrier"], {"extras"}, type_overrides={"locator": "Locator"}),
        "",
        "export const SCHEMA_FIELD_SPECS = {",
        *spec_lines,
        "} as const;",
        "",
    ]
    return "\n".join(lines)


def main() -> int:
    check_mode = "--check" in sys.argv[1:]
    schemas = load_schemas()
    outputs = [
        (SWIFT_OUT, render_swift(schemas)),
        (TS_OUT, render_ts(schemas)),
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
            print(f"stale generated contract file: {rel} (run: python3 Scripts/gen-contract.py)", file=sys.stderr)
        return 1
    if check_mode:
        print("contract codegen ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
