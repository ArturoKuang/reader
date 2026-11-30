import AsyncStorage from "@react-native-async-storage/async-storage";
import type { HighlightRecord, NoteRecord } from "../contract/types";
import type { RegisterBookRequest } from "../sync/wire";
import { parseShelf, shelfKey, type BookShelf } from "./shelf";

/**
 * Per-book write queue for a book's shelf (highlights + notes), owned by the module rather than a
 * reader screen, so it survives leaving and reopening the book.
 *
 * Invariant: no change ever reaches the outbox after a newer change to the same record, and every
 * change stays journaled until it reaches the outbox or a newer change to that record got there
 * first. That holds across a slow, hung or failing publish, leaving and reopening the book, and
 * the process dying at any step. While a record is journaled, pulled sync copies never overwrite
 * that record, while unrelated records in the same book still merge normally.
 *
 * How:
 * - Each change gets a revision, increasing per book. Its sync intent (the records to put or
 *   delete) goes into a journal stored in AsyncStorage, written before the shelf itself in the
 *   same ordered storage lane. A change that is on disk therefore always has its intent on disk.
 * - The publish lane applies journal entries in revision order. Right before each outbox write
 *   it checks a per-record fence: an entry older than the last one applied to that record is
 *   dropped. The engine stages a change synchronously when called, so the fence check and the
 *   outbox write happen in the same tick. A timed-out publish that finishes late cannot
 *   overwrite a newer one.
 * - An entry leaves the journal only after the outbox accepted it; a failed one is retried on the
 *   next drain (a new change, opening the book, or a finished sync pass). At
 *   startup the journal is read back and replayed before any sync merge: while entries are
 *   pending, pulled copies are stale, so callers skip `mergeShelf` (see `hasPendingPublish`).
 * - Storage and publish are separate lanes: a failed or hung publish never holds a local save.
 */

/** A publish that has not settled by then stops holding the lane; it stays journaled. */
export const PUBLISH_TIMEOUT_MS = 30_000;

/** One change's sync intent. Plain data so it can be journaled and replayed after a restart. */
export interface ShelfChange {
  book: RegisterBookRequest;
  deleteHighlights: string[];
  deleteNotes: string[];
  putHighlights: HighlightRecord[];
  putNotes: NoteRecord[];
}

interface JournalEntry extends ShelfChange {
  rev: number;
}

/** The outbox calls a change needs. `SyncController` satisfies it. */
export interface ShelfPublisher {
  ensureBook(input: RegisterBookRequest): Promise<unknown>;
  putHighlight(bookId: string, highlight: HighlightRecord): Promise<void>;
  putNote(bookId: string, note: NoteRecord): Promise<void>;
  deleteHighlight(bookId: string, highlightId: string): Promise<void>;
  deleteNote(bookId: string, noteId: string): Promise<void>;
}

export function journalKey(bookId: string): string {
  return `${shelfKey(bookId)}.journal`;
}

type EntryState = "queued" | "running" | "timedOut" | "failed";

interface Waiter {
  resolve: () => void;
  reject: (cause: unknown) => void;
}

interface BookLanes {
  /** Resolves once the stored journal has been read back. */
  hydrated: Promise<void>;
  storage: Promise<void>;
  /** Newest serialized shelf queued for storage and not yet written. */
  latest: string | null;
  pendingStorage: number;
  /** Unapplied changes, in revision order. */
  journal: JournalEntry[];
  states: Map<number, EntryState>;
  nextRev: number;
  /** Revision last applied to each record ("highlight:id" / "note:id"). */
  fences: Map<string, number>;
  publisher: ShelfPublisher | null;
  draining: boolean;
  /** The current (or last) drain run. */
  drainRun: Promise<void>;
  drained: Set<() => void>;
  waiters: Map<number, Waiter>;
}

const books = new Map<string, BookLanes>();

function parseJournal(raw: string | null): JournalEntry[] {
  if (!raw) return [];
  try {
    const value = JSON.parse(raw) as unknown;
    if (!Array.isArray(value)) return [];
    return value.filter(
      (entry): entry is JournalEntry =>
        typeof entry === "object" &&
        entry !== null &&
        typeof (entry as JournalEntry).rev === "number" &&
        Array.isArray((entry as JournalEntry).putNotes) &&
        Array.isArray((entry as JournalEntry).putHighlights) &&
        Array.isArray((entry as JournalEntry).deleteNotes) &&
        Array.isArray((entry as JournalEntry).deleteHighlights),
    );
  } catch {
    return [];
  }
}

function lanes(bookId: string): BookLanes {
  const existing = books.get(bookId);
  if (existing) return existing;
  const entry: BookLanes = {
    hydrated: Promise.resolve(),
    storage: Promise.resolve(),
    latest: null,
    pendingStorage: 0,
    journal: [],
    states: new Map(),
    nextRev: 1,
    fences: new Map(),
    publisher: null,
    draining: false,
    drainRun: Promise.resolve(),
    drained: new Set(),
    waiters: new Map(),
  };
  entry.hydrated = AsyncStorage.getItem(journalKey(bookId)).then(
    (raw) => {
      const stored = parseJournal(raw).sort((a, b) => a.rev - b.rev);
      if (stored.length === 0) return;
      // Changes from before the restart go first; ones queued since are renumbered after them.
      // Nothing has been applied yet (the publish lane waits for this), so no fence is stale.
      let rev = stored[stored.length - 1].rev;
      const fresh = entry.journal;
      const renumbered = new Map<number, number>();
      for (const change of fresh) {
        rev += 1;
        renumbered.set(change.rev, rev);
        change.rev = rev;
      }
      const states = new Map<number, EntryState>();
      for (const change of stored) states.set(change.rev, "queued");
      for (const [from, to] of renumbered) states.set(to, entry.states.get(from) ?? "queued");
      const waiters = new Map<number, Waiter>();
      for (const [from, waiter] of entry.waiters) waiters.set(renumbered.get(from) ?? from, waiter);
      entry.journal = [...stored, ...fresh];
      entry.states = states;
      entry.waiters = waiters;
      entry.nextRev = rev + 1;
    },
    () => undefined,
  );
  books.set(bookId, entry);
  return entry;
}

/** Queues a storage-lane task that writes the journal as it is when the task runs. */
function writeJournal(bookId: string, entry: BookLanes): Promise<void> {
  const task = entry.storage.then(() =>
    AsyncStorage.setItem(journalKey(bookId), JSON.stringify(entry.journal)),
  );
  entry.storage = task.catch(() => undefined);
  return task;
}

/** Any journaled change, including one that timed out or failed and is waiting for a retry. */
function isPending(entry: BookLanes): boolean {
  return entry.journal.length > 0;
}

function notifyIfDrained(entry: BookLanes): void {
  if (entry.draining || isPending(entry)) return;
  for (const listener of [...entry.drained]) listener();
}

function finish(bookId: string, entry: BookLanes, rev: number, failure?: unknown): void {
  const waiter = entry.waiters.get(rev);
  entry.waiters.delete(rev);
  if (failure !== undefined) {
    // A timed-out change is still the outbox's to finish; its late completion settles it here.
    // A failed one stays journaled and is retried on the next drain; fences keep that safe.
    entry.states.set(rev, failure instanceof PublishTimeout ? "timedOut" : "failed");
    waiter?.reject(failure);
    return;
  }
  entry.journal = entry.journal.filter((change) => change.rev !== rev);
  entry.states.delete(rev);
  void writeJournal(bookId, entry).catch(() => undefined);
  waiter?.resolve();
  notifyIfDrained(entry);
}

class PublishTimeout extends Error {
  constructor() {
    super("shelf publish timed out");
  }
}

/**
 * Applies one change. Each outbox write is fenced: it is skipped when a newer revision already
 * reached that record. The check and the call are in the same tick, and the engine stages
 * synchronously, so a late older change cannot slip in between.
 */
async function apply(bookId: string, entry: BookLanes, publisher: ShelfPublisher, change: JournalEntry) {
  await publisher.ensureBook(change.book);
  const claim = (keys: string[]): boolean => {
    if (keys.some((key) => (entry.fences.get(key) ?? 0) > change.rev)) return false;
    for (const key of keys) entry.fences.set(key, change.rev);
    return true;
  };
  for (const id of change.deleteHighlights) {
    if (claim([`highlight:${id}`, `note:${id}`])) await publisher.deleteHighlight(bookId, id);
  }
  for (const id of change.deleteNotes) {
    if (claim([`note:${id}`])) await publisher.deleteNote(bookId, id);
  }
  for (const highlight of change.putHighlights) {
    if (claim([`highlight:${highlight.id}`])) await publisher.putHighlight(bookId, highlight);
  }
  for (const note of change.putNotes) {
    if (claim([`note:${note.id}`])) await publisher.putNote(bookId, note);
  }
}

function withTimeout(task: Promise<void>, ms: number): Promise<void> {
  return new Promise<void>((resolve, reject) => {
    const timer = setTimeout(() => reject(new PublishTimeout()), ms);
    (timer as ReturnType<typeof setTimeout> & { unref?: () => void }).unref?.();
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

/** Runs queued changes one at a time, in revision order, with the book's current publisher. */
function drain(bookId: string, entry: BookLanes): Promise<void> {
  if (entry.draining) return entry.drainRun;
  entry.draining = true;
  // Each drain gives failed changes one more try, in revision order with the rest.
  for (const [rev, state] of entry.states) if (state === "failed") entry.states.set(rev, "queued");
  entry.drainRun = drainLoop(bookId, entry);
  return entry.drainRun;
}

async function drainLoop(bookId: string, entry: BookLanes): Promise<void> {
  try {
    await entry.hydrated;
    for (;;) {
      const publisher = entry.publisher;
      const next = entry.journal.find((change) => entry.states.get(change.rev) === "queued");
      if (!publisher || !next) break;
      entry.states.set(next.rev, "running");
      const run = apply(bookId, entry, publisher, next);
      // However long it takes, the change leaves the journal only when it really settles.
      run.then(
        () => {
          if (entry.states.get(next.rev) === "timedOut") finish(bookId, entry, next.rev);
        },
        (cause: unknown) => {
          if (entry.states.get(next.rev) === "timedOut") finish(bookId, entry, next.rev, cause);
        },
      );
      try {
        await withTimeout(run, PUBLISH_TIMEOUT_MS);
        finish(bookId, entry, next.rev);
      } catch (cause) {
        finish(bookId, entry, next.rev, cause);
      }
    }
  } finally {
    entry.draining = false;
  }
  notifyIfDrained(entry);
}

export interface QueuedShelfWrite {
  stored: Promise<void>;
  /** Settles when the change reached the outbox (or was superseded), fails on error or timeout. */
  published: Promise<void>;
}

/**
 * Queues one action's storage write and (optionally) its sync intent. Call order is action order.
 * `publisher` is the sync controller of that moment; the book's queue keeps using the newest one.
 */
export function queueShelfWrite(
  bookId: string,
  serialized: string,
  change?: ShelfChange,
  publisher?: ShelfPublisher | null,
): QueuedShelfWrite {
  const entry = lanes(bookId);
  if (publisher) entry.publisher = publisher;
  entry.latest = serialized;
  entry.pendingStorage += 1;

  let published: Promise<void> = Promise.resolve();
  if (change) {
    const rev = entry.nextRev;
    entry.nextRev += 1;
    const journaled: JournalEntry = { ...change, rev };
    entry.journal.push(journaled);
    entry.states.set(rev, "queued");
    published = new Promise<void>((resolve, reject) => {
      entry.waiters.set(rev, { resolve, reject });
    });
    // Callers may ignore the outcome; the journal, not this promise, is what keeps the change.
    published.catch(() => undefined);
  }

  // Intent first, then the shelf: a save that is on disk always has its sync intent on disk.
  const stored = entry.storage
    .then(() => entry.hydrated)
    .then(async () => {
      if (change) await AsyncStorage.setItem(journalKey(bookId), JSON.stringify(entry.journal));
      await AsyncStorage.setItem(shelfKey(bookId), serialized);
    });
  entry.storage = stored
    .catch(() => undefined)
    .finally(() => {
      entry.pendingStorage -= 1;
      if (entry.pendingStorage === 0) entry.latest = null;
    });

  if (change) void drain(bookId, entry);
  return { stored, published };
}

/**
 * The book's shelf as the user last left it: a queued, not yet written save wins over storage.
 * Reading also loads the book's journal; with a publisher, unpublished changes are replayed.
 */
export async function readShelf(bookId: string, publisher?: ShelfPublisher | null): Promise<BookShelf> {
  const entry = lanes(bookId);
  await entry.hydrated;
  if (publisher) resumeShelfPublishes(bookId, publisher);
  if (entry.latest != null) return parseShelf(entry.latest);
  return parseShelf(await AsyncStorage.getItem(shelfKey(bookId)));
}

/** Starts (or restarts) publishing the book's journaled changes through `publisher`. */
export function resumeShelfPublishes(bookId: string, publisher: ShelfPublisher): void {
  const entry = lanes(bookId);
  entry.publisher = publisher;
  void drain(bookId, entry);
}

/**
 * True while local changes for the book have not reached the sync outbox yet (queued, running,
 * timed out or failed). Call after `readShelf`, which loads the journal from before a restart.
 */
export function hasPendingPublish(bookId: string): boolean {
  const entry = books.get(bookId);
  return entry ? isPending(entry) : false;
}

/** Record ids for `bookId` with unpublished local changes in the journal. */
export function pendingRecordIds(bookId: string): { highlights: Set<string>; notes: Set<string> } {
  const highlights = new Set<string>();
  const notes = new Set<string>();
  const entry = books.get(bookId);
  if (!entry) return { highlights, notes };
  for (const change of entry.journal) {
    for (const id of change.deleteHighlights) {
      highlights.add(id);
      notes.add(id);
    }
    for (const id of change.deleteNotes) notes.add(id);
    for (const highlight of change.putHighlights) highlights.add(highlight.id);
    for (const note of change.putNotes) notes.add(note.id);
  }
  return { highlights, notes };
}

function mergeRecordsWithPending<T extends { id: string }>(
  local: T[],
  remote: T[],
  pending: Set<string>,
): T[] {
  if (pending.size === 0) return remote;
  const localById = new Map(local.map((item) => [item.id, item]));
  const seen = new Set<string>();
  const out: T[] = [];
  for (const item of remote) {
    if (pending.has(item.id)) {
      const kept = localById.get(item.id);
      if (kept) {
        out.push(kept);
        seen.add(kept.id);
      }
    } else {
      out.push(item);
      seen.add(item.id);
    }
  }
  for (const item of local) {
    if (pending.has(item.id) && !seen.has(item.id)) {
      out.push(item);
      seen.add(item.id);
    }
  }
  return out;
}

/**
 * Merges pulled sync records into `local` per record: records with unpublished journal entries
 * keep their local state (including pending deletes), while unrelated remote records merge at once.
 */
export function mergeSyncedShelf(
  bookId: string,
  local: BookShelf,
  merge: (shelf: BookShelf) => BookShelf,
): BookShelf {
  const remote = merge(local);
  const pending = pendingRecordIds(bookId);
  if (pending.highlights.size === 0 && pending.notes.size === 0) return remote;
  return {
    ...remote,
    highlights: mergeRecordsWithPending(local.highlights, remote.highlights, pending.highlights),
    notes: mergeRecordsWithPending(local.notes, remote.notes, pending.notes),
  };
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
  await entry.hydrated;
  for (;;) {
    const run = entry.drainRun;
    const storage = entry.storage;
    await Promise.all([run, storage]);
    if (run === entry.drainRun && storage === entry.storage && !entry.draining) return;
  }
}

/** Test-only: forget all queues (what a process restart does to memory). */
export function resetShelfWritesForTests(): void {
  books.clear();
}
