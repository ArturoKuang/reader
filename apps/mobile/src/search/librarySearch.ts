/**
 * One search over the reader's notes, the books on the shelf and the words inside them.
 * Mirrors `LibrarySearch.swift`.
 */
import type { LibraryBook } from "../library/catalog";
import { sentencesOf } from "../shared/bookText";
import type { JumpTo } from "../shared/navigation";
import { readable, type TextSlice } from "../shared/passageText";
import type { EarlierNote } from "../shared/relatedNotes";
import { fold, foldedText, hasTerms, queryTerms } from "./match";

/** A line of a book that has the words the reader is looking for. */
export interface BookLine {
  book: LibraryBook;
  before: string;
  match: string;
  after: string;
  /** The words are in the order they were typed. */
  exact: boolean;
  jumpTo: JumpTo;
}

/** A passage the reader marked, in a book whose text is not on this phone. */
export interface MarkedLine {
  book: LibraryBook;
  quote: string;
  jumpTo: JumpTo;
}

/** Most shared words are on a page together without ever sharing a sentence. */
const PAGES_WITH_SCATTERED_WORDS = 60;

/** What the reader wrote comes before what they only marked. */
export function searchNotes(query: string, notes: readonly EarlierNote[]): EarlierNote[] {
  const terms = queryTerms(query);
  return notes.flatMap((note) => {
    const own = foldedText([note.word, note.question, note.body].filter(Boolean).join(" "));
    return hasTerms(terms, own, foldedText(note.quote)) ? [{ note, own: hasTerms(terms, own) }] : [];
  }).sort((a, b) => Number(b.own) - Number(a.own) || (a.note.updated < b.note.updated ? 1 : a.note.updated > b.note.updated ? -1 : 0))
    .map(({ note }) => note);
}

export function searchBooks(query: string, books: readonly LibraryBook[]): LibraryBook[] {
  const terms = queryTerms(query);
  return books.filter((book) => hasTerms(terms, foldedText(book.title)));
}

const pages = new WeakMap<TextSlice, string>();

function pageText(slice: TextSlice): string {
  let text = pages.get(slice);
  if (text === undefined) {
    text = foldedText(readable(slice.lines ?? slice.text));
    pages.set(slice, text);
  }
  return text;
}

export function searchText(query: string, book: LibraryBook, slices: readonly TextSlice[], limit = 4): BookLine[] {
  const terms = queryTerms(query);
  if (!terms.length) return [];
  const phrase = terms.join(" ");
  const exact: BookLine[] = [];
  const scattered: BookLine[] = [];
  let looked = 0;
  for (const slice of slices) {
    if (exact.length >= limit) break;
    const page = pageText(slice);
    const whole = page.includes(phrase);
    if (!whole && (exact.length + scattered.length >= limit || looked >= PAGES_WITH_SCATTERED_WORDS || !hasTerms(terms, page))) continue;
    if (!whole) looked += 1;
    for (const { start, end, text } of sentencesOf(slice)) {
      const { page, spineIndex, markdownSection } = slice;
      const line = lineIn(text, terms, phrase);
      if (line) (line.exact ? exact : scattered).push({ book, ...line, jumpTo: { line: { page, spineIndex, markdownSection, start, end } } });
    }
  }
  return [...exact, ...scattered].slice(0, limit);
}

export function searchMarked(query: string, passages: readonly MarkedLine[], limit = 4): BookLine[] {
  const terms = queryTerms(query);
  const found = passages.flatMap(({ quote, ...passage }) => {
    const line = lineIn(readable(quote), terms, terms.join(" "));
    return line ? [{ ...passage, ...line }] : [];
  });
  return [...found.filter((line) => line.exact), ...found.filter((line) => !line.exact)].slice(0, limit);
}

/** Enough of the sentence to recognise, with the words themselves always in view. */
function lineIn(sentence: string, terms: readonly string[], phrase: string): Omit<BookLine, "book" | "jumpTo"> | null {
  if (!terms.length) return null;
  const { text, starts, ends } = fold(sentence);
  if (!hasTerms(terms, text)) return null;
  const whole = text.indexOf(phrase);
  const exact = whole >= 0;
  const at = exact ? whole : text.indexOf(terms[0]!);
  const [start, end] = [starts[at]!, ends[at + (exact ? phrase : terms[0]!).length - 1]!];
  let [before, after] = [sentence.slice(0, start), sentence.slice(end)];
  if (before.length > 70) before = `…${before.slice(-60).replace(/^\S*\s/, "")}`;
  if (after.length > 110) after = `${after.slice(0, 100).replace(/\s\S*$/, "")}…`;
  return { before, match: sentence.slice(start, end), after, exact };
}

/** Most recent first, no repeats (case-insensitive), at most five. */
export function rememberSearch(recent: readonly string[], query: string): string[] {
  const value = query.trim().replace(/\s+/g, " ");
  if (!value) return [...recent];
  return [value, ...recent.filter((item) => item.toLowerCase() !== value.toLowerCase())].slice(0, 5);
}
