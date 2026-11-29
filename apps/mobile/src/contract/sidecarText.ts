import { parseReaderComment } from "./sidecar";
import type { JsonValue, SidecarFrontMatter } from "./types";

export type JsonObject = { [key: string]: JsonValue };

const HORIZONTAL_WS_EDGE =
  /^[ \t\u00A0\u1680\u2000-\u200A\u202F\u205F\u3000]+|[ \t\u00A0\u1680\u2000-\u200A\u202F\u205F\u3000]+$/g;
const WS_AND_NL_EDGE =
  /^[\t\n\u000B\u000C\r \u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+|[\t\n\u000B\u000C\r \u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+$/g;

export function trimHorizontal(text: string): string {
  return text.replace(HORIZONTAL_WS_EDGE, "");
}

export function trimWhitespaceAndNewlines(text: string): string {
  return text.replace(WS_AND_NL_EDGE, "");
}

export function splitLines(text: string): string[] {
  return text.replace(/\r\n/g, "\n").replace(/\r/g, "\n").split("\n");
}

export function isJsonObject(value: JsonValue | null | undefined): value is JsonObject {
  return value !== null && value !== undefined && typeof value === "object" && !Array.isArray(value);
}

export function parseCommentObject(line: string): JsonObject | null {
  const parsed = parseReaderComment(line);
  return isJsonObject(parsed) ? parsed : null;
}

export function readString(object: JsonObject, key: string): string | undefined {
  const value = object[key];
  return typeof value === "string" ? value : undefined;
}

export function readInt(object: JsonObject, key: string): number | undefined {
  const value = object[key];
  return typeof value === "number" && Number.isFinite(value) && Number.isInteger(value) ? value : undefined;
}

export function readNumber(object: JsonObject, key: string): number | undefined {
  const value = object[key];
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

export function readBool(object: JsonObject, key: string): boolean | undefined {
  const value = object[key];
  return typeof value === "boolean" ? value : undefined;
}

export function readRects(value: JsonValue | undefined): number[][] {
  if (!Array.isArray(value)) return [];
  const rects: number[][] = [];
  for (const row of value) {
    if (!Array.isArray(row)) continue;
    const values: number[] = [];
    for (const item of row) {
      if (typeof item === "number" && Number.isFinite(item)) {
        values.push(item);
      }
    }
    rects.push(values);
  }
  return rects;
}

export function extractExtras(object: JsonObject, known: Set<string>): JsonObject {
  const extras: JsonObject = {};
  for (const key of Object.keys(object)) {
    if (!known.has(key)) {
      extras[key] = object[key];
    }
  }
  return extras;
}

function normalizePath(path: string): string {
  const absolute = path.startsWith("/");
  const parts: string[] = [];
  for (const part of path.split("/")) {
    if (part.length === 0 || part === ".") continue;
    if (part === "..") {
      if (parts.length > 0) parts.pop();
      continue;
    }
    parts.push(part);
  }
  if (parts.length === 0) return absolute ? "/" : ".";
  return (absolute ? "/" : "") + parts.join("/");
}

export function displayTitle(document: string): string {
  const normalized = normalizePath(document);
  if (normalized === "/") return document;
  const slash = normalized.lastIndexOf("/");
  const file = slash >= 0 ? normalized.slice(slash + 1) : normalized;
  const dot = file.lastIndexOf(".");
  const stem = dot > 0 ? file.slice(0, dot) : file;
  return stem.length === 0 ? document : stem;
}

export function splitFrontMatter(text: string): {
  frontMatter: SidecarFrontMatter | null;
  body: string[];
  warnings: string[];
} {
  const all = splitLines(text);
  if (all[0] !== "---") {
    return { frontMatter: null, body: all, warnings: ["Missing front matter"] };
  }
  let index = 1;
  const fields: Record<string, string> = {};
  while (index < all.length && all[index] !== "---") {
    const line = all[index];
    const colon = line.indexOf(":");
    if (colon >= 0) {
      const key = trimHorizontal(line.slice(0, colon));
      const value = trimHorizontal(line.slice(colon + 1));
      if (key.length > 0) fields[key] = value;
    }
    index += 1;
  }
  if (index < all.length && all[index] === "---") {
    index += 1;
  }
  const parsedVersion = Number.parseInt(fields.version ?? "", 10);
  const frontMatter: SidecarFrontMatter = {
    kind: fields.reader ?? "",
    version: Number.isNaN(parsedVersion) ? 1 : parsedVersion,
    document: fields.document ?? "",
    fingerprint: fields.fingerprint ?? "",
  };
  if (fields["pdf-id"] !== undefined) frontMatter.pdfId = fields["pdf-id"];
  if (fields["epub-id"] !== undefined) frontMatter.epubId = fields["epub-id"];
  return { frontMatter, body: all.slice(index), warnings: [] };
}

export function renderFrontMatter(matter: SidecarFrontMatter, kind: string): string {
  const lines = [
    "---",
    `reader: ${kind}`,
    `version: ${matter.version}`,
    `document: ${matter.document}`,
    `fingerprint: ${matter.fingerprint}`,
  ];
  if (matter.pdfId !== undefined && matter.pdfId.length > 0) {
    lines.push(`pdf-id: ${matter.pdfId}`);
  }
  if (matter.epubId !== undefined && matter.epubId.length > 0) {
    lines.push(`epub-id: ${matter.epubId}`);
  }
  lines.push("---");
  return lines.join("\n");
}

export function blockquote(text: string): string {
  if (text.length === 0) return ">";
  return text
    .split("\n")
    .map((line) => `> ${line}`)
    .join("\n");
}

export function headingLocation(page: number | undefined, section: string | undefined): string {
  if (page !== undefined && section !== undefined && section.length > 0) {
    return `p. ${page} · ${section}`;
  }
  if (page !== undefined) return `p. ${page}`;
  if (section !== undefined && section.length > 0) return section;
  return "Untitled";
}

export function parseHeading(heading: string): { page?: number; section?: string } {
  let text = heading.startsWith("## ") ? heading.slice(3) : heading;
  text = trimHorizontal(text);
  if (text.startsWith("p. ")) {
    const rest = text.slice(3);
    const digitsMatch = /^\d+/.exec(rest);
    const digits = digitsMatch ? digitsMatch[0] : "";
    const page = digits.length > 0 ? Number.parseInt(digits, 10) : undefined;
    let section = trimHorizontal(rest.slice(digits.length));
    if (section.startsWith("·")) {
      section = trimHorizontal(section.slice(1));
    }
    return { page, section: section.length > 0 ? section : undefined };
  }
  return { page: undefined, section: text.length > 0 ? text : undefined };
}

export function defaultFrontMatter(kind: string): SidecarFrontMatter {
  return { kind, version: 1, document: "", fingerprint: "" };
}
