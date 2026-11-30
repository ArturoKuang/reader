import AsyncStorage from "@react-native-async-storage/async-storage";
import { parseShelf, shelfKey, type BookShelf } from "./shelf";

/**
 * Per-book write queue for a book's shelf (highlights + notes), owned by the module rather than a
 * reader screen. Leaving a book and reopening it mounts a new reader, but its writes still line up
 * behind the previous mount's, so an older save can never land after (and overwrite) a newer one.
 *
 * Two ordered lanes per book:
 * - storage: AsyncStorage writes, in action order.
 * - publish: sync outbox calls, in the same action order (remove then Undo is delete then put).
 * The lanes are independent, so a failed or hung publish never holds local saves back.
 */

/** A publish that has not settled by then is treated as failed so later publishes can go out. */
export const PUBLISH_TIMEOUT_MS = 30_000;

interface BookLanes {
  storage: Promise<void>;
  publish: Promise<void>;
  /** Newest serialized shelf queued for storage and not yet written. */
  latest: string | null;
  pendingStorage: number;
  pendingPublish: number;
  drained: Set<() => void>;
}

const books = new Map<string, BookLanes>();

function lanes(bookId: string): BookLanes {
  let entry = books.get(bookId);
  if (!entry) {
    entry = {
      storage: Promise.resolve(),
      publish: Promise.resolve(),
      latest: null,
      pendingStorage: 0,
      pendingPublish: 0,
      drained: new Set(),
    };
    books.set(bookId, entry);
  }
  return entry;
}

function withTimeout(task: Promise<void>, ms: number): Promise<void> {
  return new Promise<void>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error("shelf publish timed out")), ms);
    task.then(
      () => {
        clearTimeout(timer);
        resolve();
      },
      (cause: unknown) => {
        clearTimeout(timer);
        reject(cause);
      },
    );
  });
}

export interface QueuedShelfWrite {
  stored: Promise<void>;
  published: Promise<void>;
}

/**
 * Queues one action's storage write and (optionally) its sync publish. Call order is action order.
 * The publish is created lazily when its turn comes so it reads the sync state of that moment.
 */
export function queueShelfWrite(
  bookId: string,
  serialized: string,
  publish?: () => Promise<void>,
): QueuedShelfWrite {
  const entry = lanes(bookId);
  entry.latest = serialized;
  entry.pendingStorage += 1;
  const stored = entry.storage.then(() => AsyncStorage.setItem(shelfKey(bookId), serialized));
  entry.storage = stored
    .catch(() => undefined)
    .finally(() => {
      entry.pendingStorage -= 1;
      if (entry.pendingStorage === 0) entry.latest = null;
    });

  if (!publish) return { stored, published: Promise.resolve() };
  entry.pendingPublish += 1;
  const published = entry.publish.then(() => withTimeout(publish(), PUBLISH_TIMEOUT_MS));
  entry.publish = published
    .catch(() => undefined)
    .finally(() => {
      entry.pendingPublish -= 1;
      if (entry.pendingPublish === 0) for (const listener of [...entry.drained]) listener();
    });
  return { stored, published };
}

/** The book's shelf as the user last left it: a queued, not yet written save wins over storage. */
export async function readShelf(bookId: string): Promise<BookShelf> {
  const latest = books.get(bookId)?.latest;
  if (latest != null) return parseShelf(latest);
  return parseShelf(await AsyncStorage.getItem(shelfKey(bookId)));
}

/**
 * True while local changes for the book have not reached the sync outbox yet. Merging pulled sync
 * records then would apply stale (not yet dirty) remote copies over those changes.
 */
export function hasPendingPublish(bookId: string): boolean {
  return (books.get(bookId)?.pendingPublish ?? 0) > 0;
}

/** Calls `listener` each time the book's publish lane empties. Returns an unsubscribe. */
export function onPublishDrained(bookId: string, listener: () => void): () => void {
  const entry = lanes(bookId);
  entry.drained.add(listener);
  return () => {
    entry.drained.delete(listener);
  };
}

/** Resolves when every write queued so far for the book has settled (tests, debugging). */
export async function settledShelfWrites(bookId: string): Promise<void> {
  const entry = books.get(bookId);
  if (!entry) return;
  await Promise.all([entry.storage, entry.publish]);
}

/** Test-only: forget all queues. */
export function resetShelfWritesForTests(): void {
  books.clear();
}
