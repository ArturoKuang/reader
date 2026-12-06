import type { SearchEntry } from "./corpus";
import { snippet, type MatchRange, type SearchKind, type SearchMatch } from "./match";

export type SearchFilter = "all" | SearchKind;

export const KIND_LABEL: Record<SearchKind, string> = { highlight: "Highlight", note: "Note", word: "Word" };

/** "Highlight · p. 42", "Note · Chapter 3", "Word". */
export function metaLine(entry: SearchEntry): string {
  if (entry.kind === "word" || !entry.location) return KIND_LABEL[entry.kind];
  return `${KIND_LABEL[entry.kind]} · ${entry.location}`;
}

/** One line of row text: a word and its definition joined by " — ", cut around the first match. */
export function rowText(match: SearchMatch): { text: string; ranges: MatchRange[] } {
  let text = "";
  const ranges: MatchRange[] = [];
  match.record.fields.forEach((field, index) => {
    if (!field) return;
    if (text) text += " — ";
    const offset = text.length;
    for (const [start, end] of match.ranges[index] ?? []) ranges.push([start + offset, end + offset]);
    text += field;
  });
  return snippet(text, ranges);
}

/** Screen readers hear kind, text, then book and page. */
export function accessibilityText(entry: SearchEntry, text: string, bookTitle: string): string {
  const where = entry.location.startsWith("p. ") ? `page ${entry.location.slice(3)}` : entry.location;
  return [KIND_LABEL[entry.kind], text, bookTitle, where].filter(Boolean).join(", ");
}

export function filterCounts(matches: readonly SearchMatch[]): Record<SearchFilter, number> {
  const counts: Record<SearchFilter, number> = { all: matches.length, highlight: 0, note: 0, word: 0 };
  for (const match of matches) counts[match.record.kind] += 1;
  return counts;
}

export function noMatchCopy(query: string): string {
  return `Nothing matches “${query.trim()}”. Search looks in your highlights, notes and saved words, not the full text of books.`;
}

/** Most recent first, no repeats (case-insensitive), at most five. */
export function rememberSearch(recent: readonly string[], query: string): string[] {
  const value = query.trim().replace(/\s+/g, " ");
  if (!value) return [...recent];
  return [value, ...recent.filter((item) => item.toLowerCase() !== value.toLowerCase())].slice(0, 5);
}
