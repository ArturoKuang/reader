/**
 * Phone search over highlights, notes, and saved words. Pure, so the Mac can run
 * the same fixtures (docs/sync-design/spec/fixtures/search/match-cases.json).
 *
 * Rules:
 * 1. Fold text and query the same way, one character (code point) at a time:
 *    lowercase, Unicode NFKD, drop combining marks (\p{M}), and "ß" becomes "ss".
 *    Every run of whitespace becomes one space; leading and trailing space is dropped.
 * 2. The folded query splits on spaces into terms. No terms means no results.
 * 3. A record matches when every term is a substring of at least one of its fields.
 *    Fields: highlight quote; note body; word, and definition (two fields).
 */

export type SearchKind = "highlight" | "note" | "word";

export interface SearchRecord {
  id: string;
  kind: SearchKind;
  bookId: string;
  fields: readonly string[];
  /** ISO-8601 time the record was made or last edited, when known. Newer first. */
  at?: string;
  /** Position in the book's list, later = newer. Breaks ties and covers records without `at`. */
  order: number;
}

/** [start, end) offsets into the original field text (UTF-16). */
export type MatchRange = readonly [number, number];

export interface SearchMatch {
  record: SearchRecord;
  /** One entry per field, in field order. */
  ranges: MatchRange[][];
}

export interface Folded {
  text: string;
  /** For each folded UTF-16 unit, where its source character starts and ends in the original. */
  starts: number[];
  ends: number[];
}

const SPACE = /\s/u;
const MARKS = /\p{M}/gu;

function foldChar(char: string): string {
  return char.toLowerCase().normalize("NFKD").replace(MARKS, "").replace(/ß/g, "ss");
}

export function fold(text: string): Folded {
  let out = "";
  const starts: number[] = [];
  const ends: number[] = [];
  let index = 0;
  let lastUnits = 0;
  for (const char of text) {
    const end = index + char.length;
    if (SPACE.test(char)) {
      if (out.length > 0 && !out.endsWith(" ")) {
        out += " ";
        starts.push(index);
        ends.push(end);
      }
      lastUnits = 0;
    } else {
      const folded = foldChar(char);
      if (folded.length === 0) {
        // A lone combining mark belongs to the character before it, so a match keeps its accent.
        for (let unit = ends.length - lastUnits; unit < ends.length; unit += 1) ends[unit] = end;
      } else {
        for (let unit = 0; unit < folded.length; unit += 1) {
          starts.push(index);
          ends.push(end);
        }
        out += folded;
        lastUnits = folded.length;
      }
    }
    index = end;
  }
  if (out.endsWith(" ")) {
    out = out.slice(0, -1);
    starts.pop();
    ends.pop();
  }
  return { text: out, starts, ends };
}

export function queryTerms(query: string): string[] {
  const folded = fold(query).text;
  return folded ? folded.split(" ") : [];
}

function occurrences(haystack: Folded, term: string): MatchRange[] {
  const found: MatchRange[] = [];
  let from = 0;
  for (;;) {
    const at = haystack.text.indexOf(term, from);
    if (at < 0) return found;
    found.push([haystack.starts[at]!, haystack.ends[at + term.length - 1]!]);
    from = at + term.length;
  }
}

function merge(ranges: MatchRange[]): MatchRange[] {
  const sorted = [...ranges].sort((left, right) => left[0] - right[0] || left[1] - right[1]);
  const merged: [number, number][] = [];
  for (const [start, end] of sorted) {
    const last = merged[merged.length - 1];
    if (last && start <= last[1]) last[1] = Math.max(last[1], end);
    else merged.push([start, end]);
  }
  return merged;
}

/** The match for one record, or null. `terms` come from `queryTerms`. */
export function matchRecord(record: SearchRecord, terms: readonly string[]): SearchMatch | null {
  if (terms.length === 0) return null;
  const folded = record.fields.map(fold);
  const ranges: MatchRange[][] = folded.map(() => []);
  for (const term of terms) {
    let hit = false;
    folded.forEach((field, index) => {
      const found = occurrences(field, term);
      if (found.length > 0) {
        hit = true;
        ranges[index]!.push(...found);
      }
    });
    if (!hit) return null;
  }
  return { record, ranges: ranges.map(merge) };
}

export function search(records: readonly SearchRecord[], query: string): SearchMatch[] {
  const terms = queryTerms(query);
  if (terms.length === 0) return [];
  const matches: SearchMatch[] = [];
  for (const record of records) {
    const match = matchRecord(record, terms);
    if (match) matches.push(match);
  }
  return matches;
}

export interface SearchBook {
  id: string;
  title: string;
  /** Epoch ms of the last read; 0 when never read on this phone. */
  lastReadAt: number;
}

export interface SearchGroup {
  book: SearchBook;
  matches: SearchMatch[];
}

function newerFirst(left: SearchRecord, right: SearchRecord): number {
  const leftAt = left.at ?? "";
  const rightAt = right.at ?? "";
  if (leftAt !== rightAt) return leftAt < rightAt ? 1 : -1;
  return right.order - left.order;
}

/**
 * Results grouped by book: the most recently read book first, then the book with the
 * newest match, then title. Inside a book, newest record first.
 */
export function groupByBook(matches: readonly SearchMatch[], books: readonly SearchBook[]): SearchGroup[] {
  const byId = new Map(books.map((book) => [book.id, book]));
  const groups = new Map<string, SearchGroup>();
  for (const match of matches) {
    const book = byId.get(match.record.bookId);
    if (!book) continue;
    let group = groups.get(book.id);
    if (!group) {
      group = { book, matches: [] };
      groups.set(book.id, group);
    }
    group.matches.push(match);
  }
  const list = [...groups.values()];
  for (const group of list) group.matches.sort((left, right) => newerFirst(left.record, right.record));
  return list.sort(
    (left, right) =>
      right.book.lastReadAt - left.book.lastReadAt ||
      newerFirst(left.matches[0]!.record, right.matches[0]!.record) ||
      left.book.title.localeCompare(right.book.title),
  );
}

/**
 * Cut long text to about `max` characters around the first match, keeping the ranges
 * aligned. Adds "…" where text was cut.
 */
export function snippet(text: string, ranges: readonly MatchRange[], max = 160): { text: string; ranges: MatchRange[] } {
  if (text.length <= max || ranges.length === 0) return { text, ranges: [...ranges] };
  const first = ranges[0]!;
  let start = Math.max(0, first[0] - 40);
  if (start > 0) {
    const space = text.lastIndexOf(" ", start);
    start = space >= 0 && first[0] - space <= 60 ? space + 1 : start;
  }
  const end = Math.min(text.length, start + max);
  const prefix = start > 0 ? "…" : "";
  const suffix = end < text.length ? "…" : "";
  const shift = prefix.length - start;
  const kept = ranges
    .filter(([from, to]) => to > start && from < end)
    .map(([from, to]) => [Math.max(from, start) + shift, Math.min(to, end) + shift] as const);
  return { text: prefix + text.slice(start, end) + suffix, ranges: kept };
}
