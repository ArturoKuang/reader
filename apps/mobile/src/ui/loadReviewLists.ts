import type { LibraryBook } from "../library/catalog";
import { buildReviewLists, type BookReviewSource } from "../notebook/learningStore";
import { readShelf } from "../reader/shelfWrites";
import { annotationsOf } from "../search/loadCorpus";
import type { SyncController } from "./sync/SyncProvider";

/** The badge and the review session need the same notes, words and source sentences. */
export async function loadReviewListsForBooks(
  books: readonly LibraryBook[],
  sync: SyncController | null,
  nowSeconds = Date.now() / 1_000,
) {
  const source = { readShelf, mergeShelf: sync?.mergeShelf, recordsFor: sync?.recordsFor };
  const sources: BookReviewSource[] = [];
  for (const book of books) {
    const { notes, words } = await annotationsOf(book, source);
    sources.push({ book, notes, words });
  }
  return buildReviewLists(sources, nowSeconds);
}
