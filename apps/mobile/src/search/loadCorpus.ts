import type { LibraryBook } from "../library/catalog";
import { earlierNotes, type EarlierNote } from "../shared/relatedNotes";
import { passageLocator } from "../shared/navigation";
import type { BookShelf } from "../shared/shelf";
import { resolveBookAnnotations } from "../sync/bookAnnotations";
import type { LocalRecord } from "../sync/storage";
import type { MarkedLine } from "./librarySearch";

export interface CorpusSource {
  readShelf(bookId: string): Promise<BookShelf>;
  mergeShelf?(shelf: BookShelf, bookId: string): BookShelf;
  recordsFor?(bookId: string): readonly LocalRecord[];
}

/** One book's shelf on this phone together with what other devices have sent. */
export async function annotationsOf(book: LibraryBook, source: CorpusSource) {
  const { mergeShelf } = source;
  return resolveBookAnnotations(
    await source.readShelf(book.fingerprint),
    source.recordsFor?.(book.fingerprint) ?? [],
    mergeShelf ? (shelf) => mergeShelf(shelf, book.fingerprint) : undefined,
  );
}

/** The notes and kept words of every book, for finding the ones about a passage. */
export async function loadEarlierNotes(books: readonly LibraryBook[], source: CorpusSource): Promise<EarlierNote[]> {
  const found = await Promise.all(books.map(async (book) => earlierNotes(await annotationsOf(book, source), book)));
  return found.flat();
}

/** The passages marked in a book. Search reads these when the book's own text is not on this phone. */
export async function loadMarkedLines(book: LibraryBook, source: CorpusSource): Promise<MarkedLine[]> {
  const { highlights } = await annotationsOf(book, source);
  return highlights.filter(({ quote }) => quote.trim()).map(({ id, quote, page, cfi }) => {
    const locator = passageLocator(book.format, page, cfi);
    return { book, quote, jumpTo: { highlightId: id, ...(locator ? { locator } : {}) } };
  });
}
