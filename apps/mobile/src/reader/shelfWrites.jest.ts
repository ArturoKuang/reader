import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import type { HighlightRecord, NoteRecord } from "../contract/types";
import { FakeClock } from "../sync/clock";
import { MemoryCredentialStore } from "../sync/credentials";
import { SyncEngine } from "../sync/engine";
import { MockSyncServer } from "../sync/mock/server";
import { MemorySyncStorage } from "../sync/storage";
import { HttpTransport } from "../sync/transport";
import { parseShelf, serializeShelf, shelfKey, type BookShelf } from "./shelf";
import {
  hasPendingPublish,
  journalKey,
  mergeSyncedShelf,
  onPublishDrained,
  pendingRecordIds,
  PUBLISH_TIMEOUT_MS,
  queueShelfWrite,
  readShelf,
  resetShelfWritesForTests,
  settledShelfWrites,
  type ShelfChange,
  type ShelfPublisher,
} from "./shelfWrites";

const mockStorage = new Map<string, string>();
// Keys whose next setItem never lands: the process "dies" right before that write.
const mockLostWrites = new Set<string>();
jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: async (key: string) => mockStorage.get(key) ?? null,
    setItem: async (key: string, value: string) => {
      if (mockLostWrites.has(key)) return new Promise<void>(() => undefined);
      mockStorage.set(key, value);
    },
  },
}));

const SHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
const BOOK = `sha256:${SHA}`;
const identity = { sha256: SHA, size: 3, format: "pdf", title: "Book A", filename: "a.pdf", docId: "doc-a" };

function note(id: string, body: string): NoteRecord {
  return { id, quote: "q", prefix: "", suffix: "", ai: false, scope: "passage", body, extras: {} };
}

function highlight(id: string): HighlightRecord {
  return { id, color: 1, quote: "q", prefix: "", suffix: "", rects: [], extras: {} };
}

function shelf(notes: NoteRecord[], highlights: HighlightRecord[] = [highlight("h1")]): string {
  const value: BookShelf = { lastColor: 1, highlights, notes };
  return serializeShelf(value);
}

function change(parts: Partial<ShelfChange>): ShelfChange {
  return { book: identity, deleteHighlights: [], deleteNotes: [], putHighlights: [], putNotes: [], ...parts };
}

function deferred() {
  let resolve!: () => void;
  let reject!: (cause: unknown) => void;
  const promise = new Promise<void>((ok, fail) => {
    resolve = ok;
    reject = fail;
  });
  return { promise, resolve, reject };
}

async function flush() {
  for (let index = 0; index < 20; index += 1) await Promise.resolve();
}

/** A publisher that writes its outbox synchronously when called, like the engine's `stage`. */
function fakePublisher() {
  const outbox: string[] = [];
  const gates: Promise<void>[] = [];
  const publisher: ShelfPublisher & { outbox: string[]; gates: Promise<void>[]; fail: boolean } = {
    outbox,
    gates,
    fail: false,
    ensureBook: async () => {
      const gate = gates.shift();
      if (gate) await gate;
      if (publisher.fail) throw new Error("offline");
    },
    putHighlight: async (_book, value) => {
      outbox.push(`putHighlight ${value.id}`);
    },
    putNote: async (_book, value) => {
      outbox.push(`putNote ${value.id} ${value.body}`);
    },
    deleteHighlight: async (_book, id) => {
      outbox.push(`deleteHighlight ${id}`);
    },
    deleteNote: async (_book, id) => {
      outbox.push(`deleteNote ${id}`);
    },
  };
  return publisher;
}

function journal(bookId = "b"): { rev: number }[] {
  return JSON.parse(mockStorage.get(journalKey(bookId)) ?? "[]") as { rev: number }[];
}

describe("shelfWrites", () => {
  beforeEach(() => {
    mockStorage.clear();
    mockLostWrites.clear();
    resetShelfWritesForTests();
  });

  afterEach(() => {
    jest.useRealTimers();
  });

  it("publishes in call order, stores the last write and empties the journal", async () => {
    const publisher = fakePublisher();
    const slow = deferred();
    publisher.gates.push(slow.promise);
    queueShelfWrite("b", shelf([note("h1", "one")]), change({ putNotes: [note("h1", "one")] }), publisher);
    queueShelfWrite("b", shelf([note("h1", "two")]), change({ putNotes: [note("h1", "two")] }), publisher);
    await flush();
    expect(publisher.outbox).toEqual([]);
    expect(parseShelf(mockStorage.get(shelfKey("b")) ?? null).notes[0].body).toBe("two");
    expect(journal().map((entry) => entry.rev)).toEqual([1, 2]);
    slow.resolve();
    await settledShelfWrites("b");
    expect(publisher.outbox).toEqual(["putNote h1 one", "putNote h1 two"]);
    expect(journal()).toEqual([]);
    expect(hasPendingPublish("b")).toBe(false);
  });

  it("a failed publish does not stop later ones, stays journaled and is retried in order", async () => {
    const publisher = fakePublisher();
    const drained = jest.fn();
    const stop = onPublishDrained("b", drained);
    publisher.fail = true;
    const failed = queueShelfWrite("b", shelf([]), change({ putNotes: [note("h1", "one")] }), publisher);
    await expect(failed.published).rejects.toThrow("offline");
    await settledShelfWrites("b");
    // Still unpublished: callers keep skipping the merge, and nobody is told the lane drained.
    expect(hasPendingPublish("b")).toBe(true);
    expect(drained).not.toHaveBeenCalled();
    expect(journal()).toHaveLength(1);
    publisher.fail = false;
    // The next change retries the failed one first.
    queueShelfWrite("b", shelf([]), change({ putNotes: [note("h2", "two")] }), publisher);
    await settledShelfWrites("b");
    await flush();
    expect(publisher.outbox).toEqual(["putNote h1 one", "putNote h2 two"]);
    expect(hasPendingPublish("b")).toBe(false);
    expect(drained).toHaveBeenCalledTimes(1);
    expect(journal()).toEqual([]);
    stop();
  });

  it("a retried older failure does not overwrite a newer change to the same record", async () => {
    const publisher = fakePublisher();
    let failures = 1;
    const ensure = publisher.ensureBook;
    publisher.ensureBook = async (input) => {
      if (failures > 0) {
        failures -= 1;
        throw new Error("offline");
      }
      return ensure(input);
    };
    queueShelfWrite("b", shelf([]), change({ putNotes: [note("h1", "old")] }), publisher);
    queueShelfWrite("b", shelf([]), change({ putNotes: [note("h1", "new")] }), publisher);
    await settledShelfWrites("b");
    expect(publisher.outbox).toEqual(["putNote h1 new"]);
    expect(hasPendingPublish("b")).toBe(true);
    await readShelf("b", publisher);
    await settledShelfWrites("b");
    expect(publisher.outbox).toEqual(["putNote h1 new"]);
    expect(hasPendingPublish("b")).toBe(false);
  });

  it("a timed-out old draft must not publish after the newer draft", async () => {
    jest.useFakeTimers();
    const publisher = fakePublisher();
    const gate = deferred();
    publisher.gates.push(gate.promise);
    const old = queueShelfWrite("b", shelf([]), change({ putNotes: [note("h1", "older draft")] }), publisher);
    queueShelfWrite("b", shelf([]), change({ putNotes: [note("h1", "newer draft")] }), publisher);
    await flush();
    expect(hasPendingPublish("b")).toBe(true);
    jest.advanceTimersByTime(PUBLISH_TIMEOUT_MS + 1);
    await expect(old.published).rejects.toThrow("timed out");
    await settledShelfWrites("b");
    expect(publisher.outbox).toEqual(["putNote h1 newer draft"]);
    // The timed-out change stays journaled (it could still reach the outbox) until it settles,
    // and until then pulled copies are not merged.
    expect(journal().map((entry) => entry.rev)).toEqual([1]);
    expect(hasPendingPublish("b")).toBe(true);
    gate.resolve();
    await flush();
    await settledShelfWrites("b");
    expect(publisher.outbox.at(-1)).toBe("putNote h1 newer draft");
    expect(publisher.outbox).toEqual(["putNote h1 newer draft"]);
    expect(journal()).toEqual([]);
    expect(hasPendingPublish("b")).toBe(false);
  });

  it("a late timed-out change still delivers records no newer change touched", async () => {
    jest.useFakeTimers();
    const publisher = fakePublisher();
    const gate = deferred();
    publisher.gates.push(gate.promise);
    queueShelfWrite(
      "b",
      shelf([]),
      change({ putNotes: [note("h1", "old"), note("h2", "only here")] }),
      publisher,
    );
    queueShelfWrite("b", shelf([]), change({ putNotes: [note("h1", "new")] }), publisher);
    await flush();
    jest.advanceTimersByTime(PUBLISH_TIMEOUT_MS + 1);
    await flush();
    gate.resolve();
    await flush();
    await settledShelfWrites("b");
    expect(publisher.outbox).toEqual(["putNote h1 new", "putNote h2 only here"]);
  });

  it("keeps books independent", async () => {
    const publisher = fakePublisher();
    const stuck = deferred();
    publisher.gates.push(stuck.promise);
    queueShelfWrite("a", shelf([]), change({ putNotes: [note("h1", "a")] }), publisher);
    queueShelfWrite("b", shelf([]), change({ putNotes: [note("h1", "b")] }), publisher);
    await settledShelfWrites("b");
    expect(hasPendingPublish("a")).toBe(true);
    expect(hasPendingPublish("b")).toBe(false);
    stuck.resolve();
    await settledShelfWrites("a");
    expect(hasPendingPublish("a")).toBe(false);
  });

  it("reads a queued shelf before it reaches storage", async () => {
    mockStorage.set(shelfKey("b"), shelf([note("h1", "disk")]));
    queueShelfWrite("b", shelf([note("h1", "queued")]));
    expect((await readShelf("b")).notes[0].body).toBe("queued");
    await settledShelfWrites("b");
    expect((await readShelf("b")).notes[0].body).toBe("queued");
  });

  it("tells listeners when the publish lane empties", async () => {
    const publisher = fakePublisher();
    const drained = jest.fn();
    const stop = onPublishDrained("b", drained);
    const gate = deferred();
    publisher.gates.push(gate.promise);
    queueShelfWrite("b", shelf([]), change({ putNotes: [note("h1", "1")] }), publisher);
    queueShelfWrite("b", shelf([]), change({ putNotes: [note("h1", "2")] }), publisher);
    await flush();
    expect(drained).not.toHaveBeenCalled();
    gate.resolve();
    await settledShelfWrites("b");
    await flush();
    expect(drained).toHaveBeenCalledTimes(1);
    stop();
  });

  describe("across a process restart", () => {
    it("restart after the shelf write, before the publish: replays the change before any merge", async () => {
      const before = fakePublisher();
      before.gates.push(new Promise<void>(() => undefined));
      queueShelfWrite("b", shelf([note("h1", "saved")]), change({ putNotes: [note("h1", "saved")] }), before);
      await flush();
      expect(parseShelf(mockStorage.get(shelfKey("b")) ?? null).notes[0].body).toBe("saved");
      resetShelfWritesForTests();

      const after = fakePublisher();
      const gate = deferred();
      after.gates.push(gate.promise);
      const loaded = await readShelf("b", after);
      expect(loaded.notes[0].body).toBe("saved");
      expect(hasPendingPublish("b")).toBe(true);
      gate.resolve();
      await settledShelfWrites("b");
      expect(after.outbox).toEqual(["putNote h1 saved"]);
      expect(hasPendingPublish("b")).toBe(false);
      expect(journal()).toEqual([]);
    });

    it("restart between the journal write and the shelf write: the intent still reaches the outbox", async () => {
      mockStorage.set(shelfKey("b"), shelf([]));
      mockLostWrites.add(shelfKey("b"));
      const before = fakePublisher();
      before.gates.push(new Promise<void>(() => undefined));
      queueShelfWrite("b", shelf([note("h1", "typed")]), change({ putNotes: [note("h1", "typed")] }), before);
      await flush();
      expect(journal()).toHaveLength(1);
      resetShelfWritesForTests();
      mockLostWrites.clear();

      const after = fakePublisher();
      // The shelf write was lost; the replayed intent puts it in the outbox, and the next sync
      // merge brings it back (a dirty engine record is added to a shelf that lacks it).
      expect((await readShelf("b", after)).notes).toEqual([]);
      await settledShelfWrites("b");
      expect(after.outbox).toEqual(["putNote h1 typed"]);
    });

    it("restart after the outbox took the change, before the journal emptied: replay is a repeat put", async () => {
      const before = fakePublisher();
      const gate = deferred();
      before.gates.push(gate.promise);
      queueShelfWrite("b", shelf([note("h1", "once")]), change({ putNotes: [note("h1", "once")] }), before);
      await flush();
      expect(journal()).toHaveLength(1);
      // The outbox takes it, then the process dies before the emptied journal is written.
      mockLostWrites.add(journalKey("b"));
      gate.resolve();
      await flush();
      expect(before.outbox).toEqual(["putNote h1 once"]);
      expect(journal()).toHaveLength(1);
      resetShelfWritesForTests();
      mockLostWrites.clear();

      const after = fakePublisher();
      await readShelf("b", after);
      await settledShelfWrites("b");
      // Idempotent: the same record body again, never an older one.
      expect(after.outbox).toEqual(["putNote h1 once"]);
    });

    it("replays remove then Undo in order after a restart", async () => {
      const before = fakePublisher();
      before.gates.push(new Promise<void>(() => undefined));
      queueShelfWrite("b", shelf([], []), change({ deleteHighlights: ["h1"] }), before);
      queueShelfWrite(
        "b",
        shelf([note("h1", "kept")]),
        change({ putHighlights: [highlight("h1")], putNotes: [note("h1", "kept")] }),
        before,
      );
      await flush();
      resetShelfWritesForTests();

      const after = fakePublisher();
      const loaded = await readShelf("b", after);
      expect(loaded.notes[0].body).toBe("kept");
      await settledShelfWrites("b");
      expect(after.outbox).toEqual(["deleteHighlight h1", "putHighlight h1", "putNote h1 kept"]);
    });

    it("orders a change made before the journal finished loading after the journaled ones", async () => {
      const before = fakePublisher();
      before.gates.push(new Promise<void>(() => undefined));
      queueShelfWrite("b", shelf([note("h1", "old")]), change({ putNotes: [note("h1", "old")] }), before);
      await flush();
      resetShelfWritesForTests();

      const after = fakePublisher();
      queueShelfWrite("b", shelf([note("h1", "new")]), change({ putNotes: [note("h1", "new")] }), after);
      await settledShelfWrites("b");
      expect(after.outbox).toEqual(["putNote h1 old", "putNote h1 new"]);
      expect(parseShelf(mockStorage.get(shelfKey("b")) ?? null).notes[0].body).toBe("new");
    });

    it("waits for a publisher when unpaired, and keeps the change journaled", async () => {
      queueShelfWrite("b", shelf([note("h1", "x")]), change({ putNotes: [note("h1", "x")] }), null);
      await flush();
      expect(journal()).toHaveLength(1);
      resetShelfWritesForTests();
      expect((await readShelf("b")).notes[0].body).toBe("x");
      expect(hasPendingPublish("b")).toBe(true);
      const paired = fakePublisher();
      await readShelf("b", paired);
      await settledShelfWrites("b");
      expect(paired.outbox).toEqual(["putNote h1 x"]);
    });
  });

  describe("with the real sync engine and mock server", () => {
    const BASE = "http://sync.test/v1/reader";

    function harness(storage = new MemorySyncStorage(), server = new MockSyncServer({ serverId: "srv_a", now: () => "2026-01-01T00:00:00.000Z" })) {
      const session = { baseUrl: null as string | null, credential: null as string | null };
      const transport = new HttpTransport({
        fetchImpl: (input, init) => server.fetch(input, init),
        baseUrl: () => session.baseUrl,
        credential: () => session.credential,
      });
      const engine = new SyncEngine({
        transport,
        storage,
        credentials,
        clock: new FakeClock(),
        session,
        device: { deviceId: "phone-1", name: "your phone", platform: "ios", appVersion: "0.0.0" },
      });
      return { engine, server, storage };
    }
    let credentials = new MemoryCredentialStore();

    /** A publisher over the engine whose `trackBook` can be held, like a slow outbox. */
    function enginePublisher(engine: SyncEngine, holds: Promise<void>[] = []): ShelfPublisher {
      return {
        ensureBook: async (input) => {
          const hold = holds.shift();
          if (hold) await hold;
          return engine.trackBook(input);
        },
        putHighlight: (book, value) => engine.putHighlight(book, value),
        putNote: (book, value) => engine.putNote(book, value),
        deleteHighlight: (book, id) => engine.deleteHighlight(book, id),
        deleteNote: (book, id) => engine.deleteRecord(book, "note", id),
      };
    }

    beforeEach(() => {
      credentials = new MemoryCredentialStore();
    });

    async function paired() {
      const env = harness();
      env.server.issueToken("tok");
      await env.engine.pair(
        `readersync://pair?v=2&url=${encodeURIComponent(BASE)}&token=tok&server=${encodeURIComponent(env.server.serverId)}`,
      );
      await env.engine.trackBook(identity);
      return env;
    }

    it("a timed-out older note reaching the engine late does not replace the newer one on the server", async () => {
      jest.useFakeTimers({ doNotFake: ["setImmediate", "queueMicrotask", "nextTick"] });
      const env = await paired();
      const hold = deferred();
      const publisher = enginePublisher(env.engine, [hold.promise]);
      queueShelfWrite(BOOK, shelf([]), change({ putHighlights: [highlight("h1")], putNotes: [note("h1", "Older")] }), publisher);
      queueShelfWrite(BOOK, shelf([]), change({ putNotes: [note("h1", "Newer")] }), publisher);
      await flush();
      jest.advanceTimersByTime(PUBLISH_TIMEOUT_MS + 1);
      await flush();
      await settledShelfWrites(BOOK);
      hold.resolve();
      await flush();
      await settledShelfWrites(BOOK);
      jest.useRealTimers();
      await env.engine.flush();
      expect(env.server.record(BOOK, "note", "h1")?.payload.body).toBe("Newer");
      // The late change still delivered the highlight nothing newer touched.
      expect(env.server.record(BOOK, "highlight", "h1")?.deleted).toBe(false);
    });

    it("a save made before the outbox took it survives a restart and reaches the server", async () => {
      const env = await paired();
      const publisher = enginePublisher(env.engine, [new Promise<void>(() => undefined)]);
      queueShelfWrite(BOOK, shelf([note("h1", "Saved on phone")]), change({ putNotes: [note("h1", "Saved on phone")] }), publisher);
      await flush();
      expect(env.engine.recordsFor(BOOK).some((record) => record.kind === "note")).toBe(false);

      resetShelfWritesForTests();
      const restarted = harness(env.storage, env.server);
      await restarted.engine.start();
      const loaded = await readShelf(BOOK, enginePublisher(restarted.engine));
      expect(loaded.notes[0].body).toBe("Saved on phone");
      await settledShelfWrites(BOOK);
      await restarted.engine.flush();
      expect(restarted.server.record(BOOK, "note", "h1")?.payload.body).toBe("Saved on phone");
    });

    it("merges unrelated remote records per-record while protecting pending local edits and deletes", async () => {
      const failingPublisher: ShelfPublisher = {
        ensureBook: async () => undefined,
        putHighlight: async () => {
          throw new Error("offline");
        },
        putNote: async () => {
          throw new Error("offline");
        },
        deleteHighlight: async () => {
          throw new Error("offline");
        },
        deleteNote: async () => {
          throw new Error("offline");
        },
      };
      const localEdited: BookShelf = {
        lastColor: 1,
        highlights: [highlight("h1")],
        notes: [note("h1", "Local unsynced edit")],
      };
      // Edit h1 note and delete h_removed highlight+note; both fail to publish.
      await queueShelfWrite(
        BOOK,
        serializeShelf(localEdited),
        change({ putNotes: [note("h1", "Local unsynced edit")], deleteHighlights: ["h_removed"] }),
        failingPublisher,
      ).stored;
      await settledShelfWrites(BOOK);

      const pending = pendingRecordIds(BOOK);
      expect(pending.notes.has("h1")).toBe(true);
      expect(pending.highlights.has("h_removed")).toBe(true);
      expect(pending.notes.has("h_removed")).toBe(true);
      expect(pending.notes.has("h2")).toBe(false);

      // Remote has stale h1, stale h_removed (not yet deleted remotely), plus brand-new unrelated h2 highlight+note.
      const merged = mergeSyncedShelf(BOOK, localEdited, () => ({
        lastColor: 1,
        highlights: [highlight("h1"), highlight("h_removed"), highlight("h2")],
        notes: [note("h1", "Stale remote h1"), note("h_removed", "Stale deleted note"), note("h2", "New remote h2")],
      }));
      expect(merged.highlights.map((item) => item.id)).toEqual(["h1", "h2"]);
      expect(merged.notes.map((item) => [item.id, item.body])).toEqual([
        ["h1", "Local unsynced edit"],
        ["h2", "New remote h2"],
      ]);
    });
  });
});
