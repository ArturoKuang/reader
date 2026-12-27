import type { LibraryBook } from "../library/catalog";
import { earlierNotes, type EarlierNote } from "../shared/relatedNotes";
import type { BookShelf } from "../shared/shelf";
import { resolveBookAnnotations } from "../sync/bookAnnotations";
import type { LocalRecord } from "../sync/storage";
import { searchEntries, type SearchEntry } from "./corpus";

export interface CorpusSource {
  readShelf(bookId: string): Promise<BookShelf>;
  mergeShelf?(shelf: BookShelf, bookId: string): BookShelf;
  recordsFor?(bookId: string): readonly LocalRecord[];
}

/** One book's shelf on this phone together with what other devices have sent. */
async function annotationsOf(book: LibraryBook, source: CorpusSource) {
  const { mergeShelf } = source;
  return resolveBookAnnotations(
    await source.readShelf(book.fingerprint),
    source.recordsFor?.(book.fingerprint) ?? [],
    mergeShelf ? (shelf) => mergeShelf(shelf, book.fingerprint) : undefined,
  );
}

/** The notes and kept words of every book, for finding the ones about a passage. */
export async function loadEarlierNotes(books: readonly LibraryBook[], source: CorpusSource): Promise<EarlierNote[]> {
  const found = await Promise.all(books.map(async (book) => earlierNotes(await annotationsOf(book, source), book.fingerprint, book.title)));
  return found.flat();
}

/** Every book's merged shelf plus synced records, as search entries. */
export async function loadSearchCorpus(books: readonly LibraryBook[], source: CorpusSource): Promise<SearchEntry[]> {
  const entries: SearchEntry[] = [];
  for (const book of books) {
    const resolved = await annotationsOf(book, source);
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
