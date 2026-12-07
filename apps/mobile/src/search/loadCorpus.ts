import type { HighlightRecord, LookupRecord, NoteRecord, WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import type { BookShelf } from "../shared/shelf";
import { highlightFromPayload, noteFromPayload, wordFromPayload } from "../sync/payload";
import type { LocalRecord } from "../sync/storage";
import { searchEntries, type SearchEntry } from "./corpus";

export interface CorpusSource {
  readShelf(bookId: string): Promise<BookShelf>;
  mergeShelf?(shelf: BookShelf, bookId: string): BookShelf;
  recordsFor?(bookId: string): readonly LocalRecord[];
}

/** A lookup record carries its word id; search only needs where and when. */
function lookupFromPayload(id: string, payload: LocalRecord["payload"]): { wordId: string; lookup: LookupRecord } | null {
  const wordId = typeof payload.wordId === "string" ? payload.wordId : null;
  const date = typeof payload.date === "string" ? payload.date : null;
  if (!wordId || !date) return null;
  const text = (key: string) => (typeof payload[key] === "string" ? (payload[key] as string) : "");
  const lookup: LookupRecord = { id, quote: text("quote"), prefix: text("prefix"), suffix: text("suffix"), sentence: text("sentence"), date, extras: {} };
  if (typeof payload.page === "number") lookup.page = payload.page;
  if (typeof payload.section === "string") lookup.section = payload.section;
  return { wordId, lookup };
}

/** Every book's merged shelf plus synced records, as search entries. Shelf copies win over record copies. */
export async function loadSearchCorpus(books: readonly LibraryBook[], source: CorpusSource): Promise<SearchEntry[]> {
  const entries: SearchEntry[] = [];
  for (const book of books) {
    const loaded = await source.readShelf(book.fingerprint);
    const shelf = source.mergeShelf ? source.mergeShelf(loaded, book.fingerprint) : loaded;
    const highlights = new Map<string, HighlightRecord>(shelf.highlights.map((highlight) => [highlight.id, highlight]));
    const notes = new Map<string, NoteRecord>(shelf.notes.map((note) => [note.id, note]));
    const words = new Map<string, WordRecord>();
    const lookups = new Map<string, LookupRecord[]>();
    for (const record of source.recordsFor?.(book.fingerprint) ?? []) {
      if (record.deleted) continue;
      if (record.kind === "highlight" && !highlights.has(record.id)) {
        const highlight = highlightFromPayload(record.id, record.payload);
        if (highlight) highlights.set(highlight.id, highlight);
      } else if (record.kind === "note" && !notes.has(record.id)) {
        const note = noteFromPayload(record.id, record.payload);
        if (note) notes.set(note.id, note);
      } else if (record.kind === "word") {
        const word = wordFromPayload(record.id, record.payload);
        if (word) words.set(word.id, word);
      } else if (record.kind === "lookup") {
        const parsed = lookupFromPayload(record.id, record.payload);
        if (parsed) lookups.set(parsed.wordId, [...(lookups.get(parsed.wordId) ?? []), parsed.lookup]);
      }
    }
    for (const word of words.values()) word.lookups = lookups.get(word.id) ?? [];
    entries.push(
      ...searchEntries({ book, highlights: [...highlights.values()], notes: [...notes.values()], words: [...words.values()] }),
    );
  }
  return entries;
}
