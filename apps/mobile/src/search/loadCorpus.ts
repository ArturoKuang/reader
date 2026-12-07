import type { LibraryBook } from "../library/catalog";
import type { BookShelf } from "../shared/shelf";
import { resolveBookAnnotations } from "../sync/bookAnnotations";
import type { LocalRecord } from "../sync/storage";
import { searchEntries, type SearchEntry } from "./corpus";

export interface CorpusSource {
  readShelf(bookId: string): Promise<BookShelf>;
  mergeShelf?(shelf: BookShelf, bookId: string): BookShelf;
  recordsFor?(bookId: string): readonly LocalRecord[];
}

/** Every book's merged shelf plus synced records, as search entries. */
export async function loadSearchCorpus(books: readonly LibraryBook[], source: CorpusSource): Promise<SearchEntry[]> {
  const entries: SearchEntry[] = [];
  for (const book of books) {
    const loaded = await source.readShelf(book.fingerprint);
    const records = source.recordsFor?.(book.fingerprint) ?? [];
    const resolved = resolveBookAnnotations(
      loaded,
      records,
      source.mergeShelf ? (s) => source.mergeShelf!(s, book.fingerprint) : undefined,
    );
    entries.push(
      ...searchEntries({
        book,
        highlights: resolved.highlights,
        notes: resolved.notes,
        words: resolved.words,
      }),
    );
  }
  return entries;
}
