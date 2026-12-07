import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import type { HighlightRecord, NoteRecord } from "../contract/types";
import { FakeClock } from "../sync/clock";
import { MemoryCredentialStore } from "../sync/credentials";
import { SyncEngine } from "../sync/engine";
import { mergeSyncRecords } from "../sync/mergeShelf";
import { MockSyncServer } from "../../test-support/sync-mock/server";
import { MemorySyncStorage } from "../sync/storage";
import { HttpTransport } from "../sync/transport";
import { parseShelf, serializeShelf, shelfKey, type BookShelf } from "../shared/shelf";
import {
  queueShelfWrite,
  readShelf,
  resetShelfWritesForTests,
  settledShelfWrites,
} from "./shelfWrites";

const mockStorage = new Map<string, string>();
const mockHeldKeys = new Map<string, (() => void)[]>();
const mockLostKeys = new Set<string>();

jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: async (key: string) => mockStorage.get(key) ?? null,
    setItem: async (key: string, value: string) => {
      if (mockLostKeys.has(key)) return new Promise<void>(() => undefined);
      const held = mockHeldKeys.get(key);
      if (held) {
        await new Promise<void>((resolve) => held.push(resolve));
      }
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

describe("shelfWrites", () => {
  beforeEach(() => {
    mockStorage.clear();
    mockHeldKeys.clear();
    mockLostKeys.clear();
    resetShelfWritesForTests();
  });

  it("serializes per-book storage writes in call order and serves the latest unsaved overlay", async () => {
    const key = shelfKey("b");
    mockHeldKeys.set(key, []);

    const first = queueShelfWrite("b", shelf([note("h1", "A")]));
    const second = queueShelfWrite("b", shelf([note("h1", "B")]));
    await flush();

    // Neither write has landed in AsyncStorage yet, but readShelf returns the newest overlay B.
    expect(mockStorage.get(key)).toBeUndefined();
    expect((await readShelf("b")).notes[0]?.body).toBe("B");
    expect(mockHeldKeys.get(key)).toHaveLength(1);

    // Release write A: storage briefly sees A, while the overlay still protects B until B lands.
    mockHeldKeys.get(key)!.shift()!();
    await first;
    await flush();
    expect(parseShelf(mockStorage.get(key) ?? null).notes[0]?.body).toBe("A");
    expect((await readShelf("b")).notes[0]?.body).toBe("B");

    // Release write B: storage now holds B and overlay clears cleanly.
    mockHeldKeys.get(key)!.shift()!();
    await second;
    await settledShelfWrites("b");
    expect(parseShelf(mockStorage.get(key) ?? null).notes[0]?.body).toBe("B");
    expect((await readShelf("b")).notes[0]?.body).toBe("B");
  });

  it("keeps different books on independent storage lanes", async () => {
    mockHeldKeys.set(shelfKey("a"), []);
    const slowA = queueShelfWrite("a", shelf([note("h1", "slow")]));
    await queueShelfWrite("b", shelf([note("h2", "fast")]));

    expect(parseShelf(mockStorage.get(shelfKey("b")) ?? null).notes[0]?.body).toBe("fast");
    expect(mockStorage.get(shelfKey("a"))).toBeUndefined();

    mockHeldKeys.get(shelfKey("a"))!.shift()!();
    await slowA;
    expect(parseShelf(mockStorage.get(shelfKey("a")) ?? null).notes[0]?.body).toBe("slow");
  });

  it("waits for engine persistence before writing the shelf (engine saved before shelf)", async () => {
    const engineGate = deferred();
    const write = queueShelfWrite("b", shelf([note("h1", "after engine")]), engineGate.promise);
    await flush();

    // Shelf write has not touched AsyncStorage while engine persistence is still running.
    expect(mockStorage.get(shelfKey("b"))).toBeUndefined();
    // Overlay still exposes the edit immediately for in-memory readers.
    expect((await readShelf("b")).notes[0]?.body).toBe("after engine");

    engineGate.resolve();
    await write;
    expect(parseShelf(mockStorage.get(shelfKey("b")) ?? null).notes[0]?.body).toBe("after engine");
  });

  it("never lets a failed or never-started engine block ordered local shelf saves", async () => {
    const failingEngine = Promise.reject(new Error("engine persist failed"));
    const first = queueShelfWrite("b", shelf([note("h1", "first")]), failingEngine);
    const second = queueShelfWrite("b", shelf([note("h1", "second")]));
    await Promise.all([first, second]);
    await settledShelfWrites("b");

    expect(parseShelf(mockStorage.get(shelfKey("b")) ?? null).notes[0]?.body).toBe("second");

    // A never-started SyncEngine also must not block local shelf writes.
    const server = new MockSyncServer({ serverId: "srv_a", now: () => "2026-01-01T00:00:00.000Z" });
    const session = { baseUrl: null as string | null, credential: null as string | null };
    const engine = new SyncEngine({
      transport: new HttpTransport({
        fetchImpl: (input, init) => server.fetch(input, init),
        baseUrl: () => session.baseUrl,
        credential: () => session.credential,
      }),
      storage: new MemorySyncStorage(),
      credentials: new MemoryCredentialStore(),
      clock: new FakeClock(),
      session,
      device: { deviceId: "phone-1", name: "phone", platform: "ios", appVersion: "1.0.0" },
    });
    const third = queueShelfWrite(
      BOOK,
      shelf([note("h1", "never-started")]),
      engine.applyLocalShelf(BOOK, identity, { putNotes: [note("h1", "never-started")] }),
    );
    await third;
    expect(parseShelf(mockStorage.get(shelfKey(BOOK)) ?? null).notes[0]?.body).toBe("never-started");
  });

  it("kill between engine save and shelf save: engine pushes on restart and shelf converges after ack", async () => {
    const server = new MockSyncServer({ serverId: "srv_a", now: () => "2026-01-01T00:00:00.000Z" });
    const storage = new MemorySyncStorage();
    const credentials = new MemoryCredentialStore();
    const clock = new FakeClock();
    const makeEngine = () => {
      const session = { baseUrl: null as string | null, credential: null as string | null };
      const transport = new HttpTransport({
        fetchImpl: (input, init) => server.fetch(input, init),
        baseUrl: () => session.baseUrl,
        credential: () => session.credential,
      });
      return new SyncEngine({
        transport,
        storage,
        credentials,
        clock,
        session,
        device: { deviceId: "phone-1", name: "phone", platform: "ios", appVersion: "1.0.0" },
      });
    };

    const engine = makeEngine();
    server.issueToken("tok");
    const base = "http://sync.test/v1/reader";
    await engine.pair(
      `readersync://pair?v=2&url=${encodeURIComponent(base)}&token=tok&server=${encodeURIComponent(server.serverId)}`,
    );

    // Seed v1 in both engine and shelf.
    const v1 = note("h1", "v1");
    await queueShelfWrite(
      BOOK,
      shelf([v1]),
      engine.applyLocalShelf(BOOK, identity, { putHighlights: [highlight("h1")], putNotes: [v1] }),
    );
    await engine.flush();
    expect(parseShelf(mockStorage.get(shelfKey(BOOK)) ?? null).notes[0]?.body).toBe("v1");

    // Simulate process kill between engine save and AsyncStorage shelf save.
    mockLostKeys.add(shelfKey(BOOK));
    const v2 = note("h1", "v2-survives-kill");
    const engineSaved = engine.applyLocalShelf(BOOK, identity, { putNotes: [v2] });
    void queueShelfWrite(BOOK, shelf([v2]), engineSaved);
    await engineSaved;
    await flush();

    // Engine storage has v2 dirty; shelf on disk still has stale v1.
    expect(storage.snapshot?.records.find((r) => r.kind === "note" && r.id === "h1")?.payload.body).toBe(
      "v2-survives-kill",
    );
    expect(parseShelf(mockStorage.get(shelfKey(BOOK)) ?? null).notes[0]?.body).toBe("v1");

    // App restarts: in-memory shelf queue is gone, fresh engine loads from same storage, pushes & acks.
    mockLostKeys.delete(shelfKey(BOOK));
    resetShelfWritesForTests();
    const restarted = makeEngine();
    await restarted.start();

    const acked = restarted.recordsFor(BOOK).find((r) => r.kind === "note" && r.id === "h1");
    expect(acked?.dirty).toBe(false);
    expect(acked?.payload.body).toBe("v2-survives-kill");

    const merged = mergeSyncRecords(await readShelf(BOOK), restarted.recordsFor(BOOK));
    expect(merged.notes.find((n) => n.id === "h1")?.body).toBe("v2-survives-kill");
  });
});
