import AsyncStorage from "@react-native-async-storage/async-storage";
import { parseShelf, shelfKey, type BookShelf } from "../shared/shelf";

/**
 * Per-book serialized local shelf storage lane plus latest unsaved-shelf overlay.
 *
 * The sync engine outbox (`SyncEngine.applyLocalShelf`) is the single durable write path.
 * Each shelf write chains behind the book's previous shelf write and awaits `enginePromise`
 * (ignoring engine failures) before persisting to AsyncStorage so:
 *  - local shelf saves for a book stay strictly ordered,
 *  - engine outbox persistence lands before the local shelf write,
 *  - a failed or never-started engine never blocks local persistence, and
 *  - reopening a book before a queued write finishes reads the latest unsaved snapshot.
 */

interface PendingOverlay {
  serialized: string;
  token: object;
}

const lanes = new Map<string, Promise<void>>();
const latestPending = new Map<string, PendingOverlay>();

const noop = () => undefined;

/**
 * Queue a serialized shelf write for one book.
 * When `enginePromise` is provided, waits for it to settle (catching rejections)
 * before writing the local shelf to AsyncStorage.
 */
export function queueShelfWrite(
  bookId: string,
  serialized: string,
  enginePromise?: Promise<void>,
): Promise<void> {
  const token = {};
  latestPending.set(bookId, { serialized, token });
  const previous = lanes.get(bookId) ?? Promise.resolve();
  // Attach rejection handler synchronously so a failing engine save never triggers
  // an unhandledRejection while waiting behind an earlier shelf write.
  const engineSettled = enginePromise ? enginePromise.catch(noop) : Promise.resolve();
  const step = previous
    .catch(noop)
    .then(() => engineSettled)
    .then(() => AsyncStorage.setItem(shelfKey(bookId), serialized))
    .finally(() => {
      if (latestPending.get(bookId)?.token === token) latestPending.delete(bookId);
      if (lanes.get(bookId) === lane) lanes.delete(bookId);
    });
  const lane = step.catch(noop);
  lanes.set(bookId, lane);
  return step;
}

/**
 * Read a book's shelf, preferring the latest queued-but-unwritten snapshot over
 * AsyncStorage so remounting or visiting Library/Notebook never sees stale disk state.
 */
export async function readShelf(bookId: string): Promise<BookShelf> {
  const pending = latestPending.get(bookId);
  if (pending) return parseShelf(pending.serialized);
  return parseShelf(await AsyncStorage.getItem(shelfKey(bookId)));
}

/** Test helper: wait until queued shelf writes for one book (or all books) have settled. */
export async function settledShelfWrites(bookId?: string): Promise<void> {
  if (bookId !== undefined) {
    while (true) {
      const pending = lanes.get(bookId);
      if (!pending) return;
      await pending;
      if (lanes.get(bookId) === pending) return;
    }
  }
  while (lanes.size > 0) {
    const snapshot = [...lanes.values()];
    await Promise.all(snapshot);
    if (snapshot.every((entry) => ![...lanes.values()].includes(entry))) return;
  }
}

/** Test helper: clear in-memory lanes and overlays to model a process restart. */
export function resetShelfWritesForTests(): void {
  lanes.clear();
  latestPending.clear();
}
