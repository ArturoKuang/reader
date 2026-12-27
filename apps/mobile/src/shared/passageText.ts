/**
 * Reading a passage as text: finding a quoted phrase, and splitting sentences.
 * Mirrors `LooseText.swift` and `Sentences.swift`. Also runs inside the book viewer.
 */

export interface TextRange {
  start: number;
  end: number;
}

/** The text of one page, chapter or article section. */
export interface TextSlice {
  page?: number;
  spineIndex?: number;
  markdownSection?: number;
  anchorID?: string;
  section?: string;
  text: string;
  /** The same text of a printed page, character for character, with its line breaks. */
  lines?: string;
  /** Where each paragraph starts, for a chapter whose text runs them together. */
  blocks?: number[];
}

/** The letters and digits of a text, folded, each with the UTF-16 range it came from. */
export interface Letters {
  units: string;
  starts: number[];
  ends: number[];
}

const letter = /[\p{L}\p{N}]/u;
const marks = /\p{M}/gu;

export function lettersOf(text: string): Letters {
  let units = "";
  const starts: number[] = [];
  const ends: number[] = [];
  for (let at = 0; at < text.length; ) {
    const code = text.charCodeAt(at);
    if (code < 128) {
      const digit = code > 47 && code < 58;
      const upper = code > 64 && code < 91;
      if (digit || upper || (code > 96 && code < 123)) {
        units += upper ? String.fromCharCode(code + 32) : text[at];
        starts.push(at);
        ends.push(at + 1);
      }
      at += 1;
      continue;
    }
    const character = String.fromCodePoint(text.codePointAt(at)!);
    const end = at + character.length;
    if (letter.test(character)) {
      // Folding can produce several characters ("ﬁ" becomes "fi").
      const folded = character.normalize("NFKD").replace(marks, "").toLowerCase();
      for (let unit = 0; unit < folded.length; unit += 1) {
        units += folded[unit];
        starts.push(at);
        ends.push(end);
      }
    }
    at = end;
  }
  return { units, starts, ends };
}

/**
 * Finds a phrase copied from a book even when the copy lost a line break, a hyphen at the end
 * of a line, or the shape of a quotation mark. Letters and digits must still agree, in order,
 * so a phrase the book does not contain is never matched to a line that is close.
 */
export function looseRange(phrase: string, text: string | Letters, from = 0): TextRange | null {
  const needle = lettersOf(phrase).units;
  if (!needle) return null;
  const { units, starts, ends } = typeof text === "string" ? lettersOf(text) : text;
  for (let at = units.indexOf(needle); at >= 0; at = units.indexOf(needle, at + 1)) {
    if (starts[at]! >= from) return { start: starts[at]!, end: ends[at + needle.length - 1]! };
  }
  return null;
}

/** A quote may skip words with an ellipsis. The range runs from its first part to its last. */
export function looseQuoteRange(quote: string, text: string | Letters, from = 0): TextRange | null {
  const letters = typeof text === "string" ? lettersOf(text) : text;
  let found: TextRange | null = null;
  for (const part of quote.replace(/\.\.\./g, "…").split("…")) {
    if (!letter.test(part)) continue;
    const next = looseRange(part, letters, found ? found.end : from);
    if (!next) return null;
    found = found ? { start: found.start, end: next.end } : next;
  }
  return found;
}

const abbreviations = new Set((
  "mr mrs ms dr prof st jr sr vs etc e.g i.e cf al fig no vol ch p pp ed eds gen col sen rep hon rev"
).split(" "));
const space = /\s/;
const lower = /\p{Ll}/u;

function endsAbbreviation(text: string, dot: number): boolean {
  let start = dot;
  while (start > 0 && /[\p{L}.]/u.test(text[start - 1]!)) start -= 1;
  const word = text.slice(start, dot);
  // An initial, as in "J. Smith". "I" also ends sentences.
  if (word.length === 1 && word !== "i" && word !== "I") return /\p{Lu}/u.test(word);
  return abbreviations.has(word.toLowerCase());
}

/** Where each sentence of a paragraph begins and ends. */
export function sentenceRanges(text: string): TextRange[] {
  const found: TextRange[] = [];
  let start = -1;
  let open = false; // Something has been said since the last sentence ended.
  let last = 0;
  function close(end: number) {
    found.push({ start, end });
    start = -1;
    open = false;
  }
  for (let at = 0; at < text.length; at += 1) {
    const character = text[at]!;
    if (space.test(character)) continue;
    if (start < 0) start = at;
    last = at + 1;
    if (letter.test(character) || /[\uD800-\uDFFF]/.test(character)) open = true;
    if (!open) continue;
    if ("。！？".includes(character)) {
      close(at + 1);
    } else if (".!?…".includes(character)) {
      let next = at + 1;
      while (next < text.length && ".!?…\"'”’)]»".includes(text[next]!)) next += 1;
      let following = next;
      while (following < text.length && space.test(text[following]!)) following += 1;
      if (following === text.length) close(next);
      else if (following > next && !(character === "." && endsAbbreviation(text, at)) && !lower.test(text[following]!)) close(next);
      at = Math.max(at, next - 1);
      last = Math.max(last, next);
    }
  }
  if (open) close(last);
  return found;
}

/** What a passage says, without the line breaks and split words of its page. */
export function readable(text: string): string {
  return text.replace(/(\p{L})-\s*\n\s*(?=\p{Ll})/gu, "$1").replace(/\s+/g, " ").trim();
}
