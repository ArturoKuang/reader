import type { LibraryBook } from "../library/catalog";
import { buildReviewLists, type BookReviewSource } from "../notebook/learningStore";
import { readShelf } from "../reader/shelfWrites";
import { annotationsOf } from "../search/loadCorpus";
import type { SyncController } from "./sync/SyncProvider";

export async function reviewSource(book: LibraryBook, sync: SyncController | null): Promise<BookReviewSource> {
  const { notes, words } = await annotationsOf(book, {
    readShelf, mergeShelf: sync?.mergeShelf, recordsFor: sync?.recordsFor,
  });
  return { book, notes, words };
}

/** The badge and the review session need the same notes, words and source sentences. */
export async function loadReviewListsForBooks(
  books: readonly LibraryBook[],
  sync: SyncController | null,
  nowSeconds = Date.now() / 1_000,
) {
  const sources: BookReviewSource[] = [];
  // Keep native storage requests bounded. Promise.all preserves library order.
  const batchSize = 48;
  for (let start = 0; start < books.length; start += batchSize) {
    const batch = books.slice(start, start + batchSize);
    sources.push(...await Promise.all(batch.map((book) => reviewSource(book, sync))));
  }
  return buildReviewLists(sources, nowSeconds);
}
