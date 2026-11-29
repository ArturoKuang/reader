import type {
  HighlightRecord,
  JsonValue,
  LookupRecord,
  MarkRecord,
  NoteRecord,
  WordRecord,
} from "./types";

/**
 * Compact JSON for `<!-- reader {…} -->`. Keys are sorted by Unicode code point.
 * `--` inside a string is written as `\u002d\u002d` so the comment cannot close
 * early (`JSONValue.escape`).
 */

const MAX_EXACT_DOUBLE_INT = 9_007_199_254_740_992;

export function compareCodePoints(left: string, right: string): number {
  const iterLeft = left[Symbol.iterator]();
  const iterRight = right[Symbol.iterator]();
  while (true) {
    const nextLeft = iterLeft.next();
    const nextRight = iterRight.next();
    if (nextLeft.done && nextRight.done) return 0;
    if (nextLeft.done) return -1;
    if (nextRight.done) return 1;
    const cpLeft = nextLeft.value.codePointAt(0) ?? 0;
    const cpRight = nextRight.value.codePointAt(0) ?? 0;
    if (cpLeft !== cpRight) return cpLeft - cpRight;
  }
}

function escapeString(value: string): string {
  let out = "";
  let previousDash = false;
  for (const char of value) {
    if (previousDash && char === "-") {
      out = out.slice(0, -1);
      out += "\\u002d\\u002d";
      previousDash = false;
      continue;
    }
    previousDash = char === "-";
    switch (char) {
      case '"':
        out += '\\"';
        break;
      case "\\":
        out += "\\\\";
        break;
      case "\n":
        out += "\\n";
        break;
      case "\r":
        out += "\\r";
        break;
      case "\t":
        out += "\\t";
        break;
      case "\b":
        out += "\\b";
        break;
      case "\f":
        out += "\\f";
        break;
      default: {
        const code = char.codePointAt(0) ?? 0;
        if (code < 0x20) {
          out += `\\u${code.toString(16).padStart(4, "0")}`;
        } else {
          out += char;
        }
      }
    }
  }
  return out;
}

/** Formats numbers to match Swift `JSONValue.encodeNumber` (`%.12g`, POSIX, lowercase `e`). */
function encodeNumber(number: number): string {
  if (!Number.isFinite(number)) return "0";
  if (Number.isInteger(number) && Math.abs(number) <= MAX_EXACT_DOUBLE_INT) {
    return number === 0 ? "0" : String(number);
  }
  const negative = Object.is(number, -0) || number < 0;
  const expText = Math.abs(number).toExponential(11);
  const [mantissa, expPart] = expText.split("e");
  const exponent = Number.parseInt(expPart, 10);
  const digits = mantissa.replace(".", "");
  const sign = negative ? "-" : "";
  if (exponent < -4 || exponent >= 12) {
    const frac = digits.slice(1).replace(/0+$/, "");
    const eSign = exponent >= 0 ? "+" : "-";
    const eAbs = String(Math.abs(exponent)).padStart(2, "0");
    return `${sign}${digits[0]}${frac.length > 0 ? `.${frac}` : ""}e${eSign}${eAbs}`;
  }
  let raw: string;
  if (exponent < 0) {
    raw = `0.${"0".repeat(-exponent - 1)}${digits}`;
  } else {
    const intPart = digits.slice(0, exponent + 1);
    const fracPart = digits.slice(exponent + 1);
    raw = fracPart.length > 0 ? `${intPart}.${fracPart}` : intPart;
  }
  if (raw.includes(".")) {
    raw = raw.replace(/0+$/, "").replace(/\.$/, "");
  }
  return `${sign}${raw}`;
}

export function compactJson(value: JsonValue): string {
  if (value === null) return "null";
  if (typeof value === "boolean") return value ? "true" : "false";
  if (typeof value === "number") return encodeNumber(value);
  if (typeof value === "string") return `"${escapeString(value)}"`;
  if (Array.isArray(value)) return `[${value.map((item) => compactJson(item)).join(",")}]`;
  const keys = Object.keys(value).sort(compareCodePoints);
  const pairs = keys.map((key) => `"${escapeString(key)}":${compactJson(value[key] ?? null)}`);
  return `{${pairs.join(",")}}`;
}

export function readerComment(value: JsonValue): string {
  return `<!-- reader ${compactJson(value)} -->`;
}

export function parseReaderComment(line: string): JsonValue | null {
  const trimmed = line.trim();
  if (!trimmed.startsWith("<!--") || !trimmed.endsWith("-->")) return null;
  let inner = trimmed.slice(4, -3).trim();
  if (!inner.startsWith("reader")) return null;
  inner = inner.slice("reader".length).trim();
  if (inner.length === 0) return null;
  try {
    return JSON.parse(inner) as JsonValue;
  } catch {
    return null;
  }
}

/** Sidecar object for a highlight. The note is a separate record with the same id. */
export function highlightSidecarObject(highlight: HighlightRecord): { [key: string]: JsonValue } {
  const object: { [key: string]: JsonValue } = { ...highlight.extras };
  object.id = highlight.id;
  object.color = highlight.color;
  if (highlight.page !== undefined) object.page = highlight.page;
  if (highlight.cfi !== undefined) object.cfi = highlight.cfi;
  object.quote = highlight.quote;
  object.prefix = highlight.prefix;
  object.suffix = highlight.suffix;
  if (highlight.section !== undefined) object.section = highlight.section;
  if (highlight.rects.length > 0) object.rects = highlight.rects;
  return object;
}

/** Sidecar object for a note. The body stays in the markdown prose, not the comment. */
export function noteSidecarObject(note: NoteRecord): { [key: string]: JsonValue } {
  const object: { [key: string]: JsonValue } = { ...note.extras };
  object.id = note.id;
  if (note.page !== undefined) object.page = note.page;
  if (note.cfi !== undefined) object.cfi = note.cfi;
  object.quote = note.quote;
  object.prefix = note.prefix;
  object.suffix = note.suffix;
  if (note.section !== undefined) object.section = note.section;
  if (note.created !== undefined) object.created = note.created;
  if (note.updated !== undefined) object.updated = note.updated;
  if (note.ai) object.ai = true;
  if (note.provider !== undefined) object.provider = note.provider;
  if (note.scope !== "passage") object.scope = note.scope;
  return object;
}

/** Sidecar object for word metadata (`words.md` header comment). */
export function wordMetaSidecarObject(word: WordRecord): { [key: string]: JsonValue } {
  const object: { [key: string]: JsonValue } = { ...word.extras };
  object.id = word.id;
  object.learned = word.learned;
  if (word.pronunciation !== undefined) object.pronunciation = word.pronunciation;
  if (word.partOfSpeech !== undefined) object.partOfSpeech = word.partOfSpeech;
  return object;
}

/** Sidecar object for one lookup. The id is stored under `lookup`. */
export function lookupSidecarObject(lookup: LookupRecord): { [key: string]: JsonValue } {
  const object: { [key: string]: JsonValue } = { ...lookup.extras };
  object.lookup = lookup.id;
  if (lookup.page !== undefined) object.page = lookup.page;
  if (lookup.cfi !== undefined) object.cfi = lookup.cfi;
  object.quote = lookup.quote;
  object.prefix = lookup.prefix;
  object.suffix = lookup.suffix;
  if (lookup.section !== undefined) object.section = lookup.section;
  if (lookup.sentence.length > 0) object.sentence = lookup.sentence;
  if (lookup.date.length > 0) object.date = lookup.date;
  return object;
}

/** Sidecar object for one vim mark (`marks.md`). */
export function markSidecarObject(mark: MarkRecord): { [key: string]: JsonValue } {
  const object: { [key: string]: JsonValue } = { ...mark.extras };
  object.id = mark.id;
  object.symbol = mark.symbol;
  object.scope = mark.scope;
  const pos = mark.position;
  if (pos.page !== undefined) object.page = pos.page;
  if (pos.scrollY !== undefined) object.scrollY = pos.scrollY;
  if (pos.zoom !== undefined) object.zoom = pos.zoom;
  if (pos.pdfX !== undefined) object.pdfX = pos.pdfX;
  if (pos.pdfY !== undefined) object.pdfY = pos.pdfY;
  if (pos.cfi !== undefined) object.cfi = pos.cfi;
  if (pos.section !== undefined) object.section = pos.section;
  if (pos.quote !== undefined) object.quote = pos.quote;
  if (pos.prefix !== undefined) object.prefix = pos.prefix;
  if (pos.suffix !== undefined) object.suffix = pos.suffix;
  if (mark.bookFingerprint !== undefined) object.bookFingerprint = mark.bookFingerprint;
  if (mark.bookPath !== undefined) object.bookPath = mark.bookPath;
  if (mark.documentTitle !== undefined) object.document = mark.documentTitle;
  if (mark.setAt.length > 0) object.setAt = mark.setAt;
  return object;
}
