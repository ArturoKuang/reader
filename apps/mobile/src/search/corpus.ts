import type { HighlightRecord, NoteRecord, WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { locationLabel } from "../notebook/items";
import type { JumpTo } from "../shared/navigation";
import type { SearchRecord } from "./match";

/** A searchable record plus what the results list needs to show and open it. */
export interface SearchEntry extends SearchRecord {
  /** Highlight color id (1...6), when the record has one. */
  color?: number;
  /** "p. 42", a section name, or "". */
  location: string;
  jumpTo?: JumpTo;
}

export interface BookRecords {
  book: LibraryBook;
  highlights: readonly HighlightRecord[];
  notes: readonly NoteRecord[];
  words: readonly WordRecord[];
}

function jumpFor(
  book: LibraryBook,
  page: number | undefined,
  cfi: string | undefined,
  highlightId?: string,
): JumpTo | undefined {
  const locator =
    book.format === "pdf" && typeof page === "number" && page > 0
      ? ({ format: "pdf", page } as const)
      : book.format === "markdown" && typeof cfi === "string" && cfi.startsWith("mdloc(")
        ? ({ format: "markdown", anchor: cfi } as const)
        : undefined;
  if (highlightId) return locator ? { highlightId, locator } : { highlightId };
  return locator ? { locator } : undefined;
}

/** Highlights (quote), notes with a body (body), and saved words (word, definition) of one book. */
export function searchEntries({ book, highlights, notes, words }: BookRecords): SearchEntry[] {
  const entries: SearchEntry[] = [];
  const colors = new Map(highlights.map((highlight) => [highlight.id, highlight.color]));
  highlights.forEach((highlight, order) => {
    if (!highlight.quote.trim()) return;
    entries.push({
      id: highlight.id,
      kind: "highlight",
      bookId: book.id,
      fields: [highlight.quote],
      order,
      color: highlight.color,
      location: locationLabel(highlight),
      jumpTo: jumpFor(book, highlight.page, highlight.cfi, highlight.id),
    });
  });
  notes.forEach((note, order) => {
    if (!note.body.trim()) return;
    const at = note.updated ?? note.created;
    entries.push({
      id: note.id,
      kind: "note",
      bookId: book.id,
      fields: [note.body],
      order,
      ...(at ? { at } : {}),
      color: colors.get(note.id),
      location: locationLabel(note),
      jumpTo: jumpFor(book, note.page, note.cfi, note.id),
    });
  });
  words.forEach((word, order) => {
    const latest = [...word.lookups].sort((left, right) => (left.date < right.date ? 1 : -1))[0];
    entries.push({
      id: word.id,
      kind: "word",
      bookId: book.id,
      fields: [word.word, word.definition],
      order,
      ...(latest?.date ? { at: latest.date } : {}),
      location: latest ? locationLabel(latest) : "",
      jumpTo: jumpFor(book, latest?.page, latest?.cfi),
    });
  });
  return entries;
}
