import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import type { HighlightRecord, NoteRecord, WordRecord } from "../contract/types";
import { wordId } from "../contract/wordId";
import { downloadBookBlob, sha256Hex } from "./blobs";
import { sameRecord } from "./canonical";
import { FakeClock } from "./clock";
import { MemoryCredentialStore } from "./credentials";
import { SyncEngine, epubChapterKey } from "./engine";
import { mergeSyncRecords } from "./mergeShelf";
import { MockSyncServer } from "../../test-support/sync-mock/server";
import { EMULATOR_BASE_URL, joinBase, parsePairingUrl, PRODUCTION_BASE_URL } from "./pairing";
import { highlightFromPayload, highlightToPayload, noteFromPayload, noteToPayload } from "./payload";
import { MemorySyncStorage, type PersistedSync, type SyncStorage } from "./storage";
import { deriveSyncStatus, ERROR_AFTER_MS, POSITION_TOAST_MS, SYNC_STATES } from "./status";
import { HttpTransport } from "./transport";
import type { ChangeInput, JsonObject } from "./wire";

const SHA = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
const BOOK = `sha256:${SHA}`;

const BASE = "http://sync.test/v1/reader";

function qr(base: string, token: string, serverId: string): string {
  return `readersync://pair?v=2&url=${encodeURIComponent(base)}&token=${encodeURIComponent(token)}&server=${encodeURIComponent(serverId)}`;
}

function highlight(id: string, quote: string): HighlightRecord {
  return {
    id,
    color: 1,
    quote,
    prefix: "pre",
    suffix: "suf",
    rects: [],
    extras: { source: "phone" },
  };
}

function harness(pullLimit = 1000) {
  const server = new MockSyncServer({ serverId: "srv_a", now: () => "2026-01-01T00:00:00.000Z" });
  const session = { baseUrl: null as string | null, credential: null as string | null };
  const transport = new HttpTransport({
    fetchImpl: (input, init) => server.fetch(input, init),
    baseUrl: () => session.baseUrl,
    credential: () => session.credential,
  });
  const storage = new MemorySyncStorage();
  const credentials = new MemoryCredentialStore();
  const clock = new FakeClock();
  const engine = new SyncEngine({
    transport,
    storage,
    credentials,
    clock,
    session,
    pullLimit,
    device: { deviceId: "phone-1", name: "your phone", platform: "ios", appVersion: "0.0.0" },
  });
  return { server, transport, storage, credentials, clock, engine, session };
}

async function pair(env: ReturnType<typeof harness>, base = BASE): Promise<void> {
  env.server.issueToken("tok");
  await env.engine.pair(qr(base, "tok", env.server.serverId));
}

async function track(env: ReturnType<typeof harness>): Promise<void> {
  await env.engine.trackBook({
    sha256: SHA,
    size: 3,
    format: "pdf",
    title: "Book A",
    filename: "a.pdf",
    docId: "doc-a",
  });
}

const HID = `h_${"ab".repeat(16)}`;

async function pushRaw(
  server: MockSyncServer,
  credential: string,
  change: ChangeInput,
): Promise<{ results: { status: string; error?: { code: string } }[] }> {
  const response = await server.fetch("http://sync.test/v1/changes", {
    method: "POST",
    headers: { authorization: `Bearer ${credential}`, "content-type": "application/json" },
    body: JSON.stringify({ batchId: crypto.randomUUID(), changes: [change] }),
  });
  return (await response.json()) as { results: { status: string; error?: { code: string } }[] };
}

describe("sync engine", () => {
  let env: ReturnType<typeof harness>;

  beforeEach(async () => {
    env = harness();
    await pair(env);
    await track(env);
  });

  it("uses the documented port only as an example and dials the QR host and port", async () => {
    expect(env.engine.origin()).toBe(BASE);
    expect(env.server.seenRequests.some((request) => request.path.startsWith("/v1/reader/v1/"))).toBe(true);
    const other = harness();
    await pair(other, EMULATOR_BASE_URL);
    expect(other.engine.origin()).toBe(EMULATOR_BASE_URL);
    expect(other.server.seenRequests[0]?.host).toBe("10.0.2.2:8789");
    expect(() => parsePairingUrl("readersync://pair?v=1&host=10.0.0.1&port=8788&token=t&server=s")).toThrow(
      /v=1/,
    );
    expect(() => parsePairingUrl("readersync://pair?token=t&server=s")).toThrow(/missing or unsupported/);
    expect(() => parsePairingUrl("readersync://pair?v=2&token=t&server=s")).toThrow(/missing url/);
    expect(() => parsePairingUrl("readersync://pair?v=2&url=ftp://files.example/v1/reader&token=t&server=s")).toThrow(
      /http or https/,
    );
    expect(joinBase(PRODUCTION_BASE_URL + "/", "/v1/changes")).toBe(`${PRODUCTION_BASE_URL}/v1/changes`);
    expect(joinBase("http://10.0.2.2:8789/v1/reader/", "/v1/health")).toBe(
      "http://10.0.2.2:8789/v1/reader/v1/health",
    );
  });

  it("creates, fast-forwards, and noops", async () => {
    await env.engine.putHighlight(BOOK, highlight(HID, "one"));
    await env.engine.flush();
    expect(env.server.record(BOOK, "highlight", HID)?.version).toBe(1);
    expect(env.server.pushes[0]?.changes[0]?.baseVersion).toBe(0);

    await env.engine.putHighlight(BOOK, highlight(HID, "two"));
    await env.engine.flush();
    expect(env.server.record(BOOK, "highlight", HID)?.version).toBe(2);
    expect(env.server.pushes.at(-1)?.changes[0]?.baseVersion).toBe(1);

    await env.engine.putHighlight(BOOK, highlight(HID, "two"));
    await env.engine.flush();
    expect(env.server.record(BOOK, "highlight", HID)?.version).toBe(2);
    expect(env.engine.exportState().records.find((record) => record.id === HID)?.dirty).toBe(false);
  });

  it("keeps a dirty local edit when both sides changed", async () => {
    await env.engine.putHighlight(BOOK, highlight(HID, "local-1"));
    await env.engine.flush();
    const mac = env.server.pairDevice({ deviceId: "mac-1", name: "your Mac", platform: "mac", kind: "mac" });
    const theirs = await pushRaw(env.server, mac, {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "highlight",
      id: HID,
      baseVersion: 1,
      deleted: false,
      clientTime: "2026-01-01T00:00:01.000Z",
      payload: { color: 2, quote: "theirs", prefix: "pre", suffix: "suf", extras: {} },
    });
    expect(theirs.results[0]?.status).toBe("applied");

    await env.engine.putHighlight(BOOK, highlight(HID, "local-2"));
    await env.engine.pull();
    expect(env.engine.exportState().records.find((record) => record.id === HID)?.payload.quote).toBe("local-2");

    await env.engine.flush();
    const local = env.engine.exportState().records.find((record) => record.id === HID);
    expect(local?.payload.quote).toBe("local-2");
    expect(local?.dirty).toBe(true);
    expect(env.engine.conflictsFor(BOOK, "highlight", HID)).not.toBeNull();
    expect(env.engine.status().state).toBe("conflict");
    expect(env.engine.status().conflictCount).toBe(1);
    expect(env.server.record(BOOK, "highlight", HID)?.payload.quote).toBe("theirs");
  });

  it("coalesces offline edits into one change and flushes that body", async () => {
    env.server.offline = true;
    await env.engine.putHighlight(BOOK, highlight(HID, "a"));
    await env.engine.putHighlight(BOOK, highlight(HID, "b"));
    await env.engine.putHighlight(BOOK, highlight(HID, "c"));
    expect(env.engine.status().pendingCount).toBe(1);
    await env.engine.flush();
    expect(env.server.pushes).toHaveLength(0);
    expect(env.engine.status().state).toBe("offline");

    env.server.offline = false;
    await env.engine.flush();
    expect(env.server.pushes).toHaveLength(1);
    expect(env.server.pushes[0]?.changes).toHaveLength(1);
    expect(env.server.record(BOOK, "highlight", HID)?.payload.quote).toBe("c");
  });

  it("replays a lost response with the same ids", async () => {
    await env.engine.putHighlight(BOOK, highlight(HID, "once"));
    await env.engine.flush();
    await env.engine.putHighlight(BOOK, highlight(HID, "twice"));
    env.server.loseResponses = 1;
    await env.engine.flush();
    expect(env.server.record(BOOK, "highlight", HID)?.version).toBe(2);
    const lost = env.server.pushes[1];

    env.server.loseResponses = 0;
    await env.engine.flush();
    expect(env.server.record(BOOK, "highlight", HID)?.version).toBe(2);
    expect(env.server.pushes[2]?.changes[0]?.changeId).toBe(lost?.changes[0]?.changeId);
    expect(env.server.pushes[2]?.batchId).toBe(lost?.batchId);
    expect(env.server.appliedChanges.filter((change) => change.id === HID)).toHaveLength(2);
  });

  it("resumes an outbox that was saved and never sent", async () => {
    let killed = true;
    const transport = new HttpTransport({
      fetchImpl: (input, init) => {
        const url = String(input);
        if (killed && url.includes("/v1/changes") && init?.method === "POST") {
          throw new TypeError("killed before send");
        }
        return env.server.fetch(input, init);
      },
      baseUrl: () => env.session.baseUrl,
      credential: () => env.session.credential,
    });
    const engine = new SyncEngine({
      transport,
      storage: env.storage,
      credentials: env.credentials,
      clock: env.clock,
      session: env.session,
      device: { deviceId: "phone-1", name: "your phone", platform: "ios", appVersion: "0.0.0" },
    });
    await engine.start();
    await engine.putHighlight(BOOK, highlight(HID, "saved"));
    await engine.flush();
    expect(env.server.record(BOOK, "highlight", HID)).toBeUndefined();
    expect(env.storage.snapshot?.inflight?.changes[0]?.payload.quote).toBe("saved");

    killed = false;
    const restarted = new SyncEngine({
      transport,
      storage: env.storage,
      credentials: env.credentials,
      clock: env.clock,
      session: env.session,
      device: { deviceId: "phone-1", name: "your phone", platform: "ios", appVersion: "0.0.0" },
    });
    await restarted.start();
    expect(env.server.record(BOOK, "highlight", HID)?.version).toBe(1);
    expect(env.server.record(BOOK, "highlight", HID)?.payload.quote).toBe("saved");
  });

  it("applies the same pull page twice without changing local records", async () => {
    await env.engine.putHighlight(BOOK, highlight(HID, "page"));
    await env.engine.flush();
    const page = await env.transport.pull(0, 100);
    const before = env.engine.exportState().records;
    env.engine.applyPulledPage(page);
    env.engine.applyPulledPage(page);
    expect(env.engine.exportState().records).toEqual(before);
  });

  it("re-pushes with baseVersion 0 after the server id changes", async () => {
    await env.engine.putHighlight(BOOK, highlight(HID, "kept"));
    await env.engine.flush();
    const marker = env.server.pushes.length;
    env.server.serverId = "srv_b";
    await env.engine.pull();
    const again = env.server.pushes.slice(marker);
    expect(again.some((batch) => batch.changes.some((change) => change.id === HID && change.baseVersion === 0))).toBe(true);
    expect(env.engine.exportState().serverId).toBe("srv_b");
    expect(env.engine.exportState().cursor).toBeGreaterThanOrEqual(0);
  });

  it("registers a forgotten book and retries the record", async () => {
    await env.engine.putHighlight(BOOK, highlight(HID, "first"));
    await env.engine.flush();
    env.server.forgetBook(BOOK);
    const next = `h_${"cd".repeat(16)}`;
    await env.engine.putHighlight(BOOK, highlight(next, "second"));
    await env.engine.flush();
    expect(env.server.record(BOOK, "highlight", next)?.payload.quote).toBe("second");
    expect(env.server.seenRequests.filter((request) => request.path.endsWith("/v1/books") && request.method === "POST").length).toBeGreaterThan(1);
  });

  it("pages until hasMore is false", async () => {
    const paged = harness(2);
    await pair(paged);
    await paged.engine.trackBook({ sha256: SHA, size: 3, format: "pdf", title: "Book A", filename: "a.pdf" });
    for (let index = 0; index < 5; index += 1) {
      await paged.engine.putHighlight(BOOK, highlight(`h_${index.toString(16).padStart(32, "0")}`, `q${index}`));
    }
    await paged.engine.flush();
    const pulls = paged.server.seenRequests.filter((request) => request.path.includes("/v1/changes?"));
    expect(pulls.length).toBeGreaterThan(1);
    expect(pulls.some((request) => request.path.includes("limit=2"))).toBe(true);
    const highlights = paged.engine.exportState().records.filter((record) => record.kind === "highlight");
    expect(highlights).toHaveLength(5);
  });

  it("deletes a highlight and its note in one batch", async () => {
    await env.engine.putHighlight(BOOK, highlight(HID, "quoted"));
    const noteRecord: NoteRecord = {
      id: HID,
      quote: "quoted",
      prefix: "pre",
      suffix: "suf",
      ai: false,
      scope: "passage",
      body: "hello",
      extras: {},
    };
    await env.engine.putNote(BOOK, noteRecord);
    await env.engine.flush();
    expect(env.server.record(BOOK, "highlight", HID)?.payload.noteId).toBeUndefined();
    expect(env.server.record(BOOK, "note", HID)?.payload.body).toBe("hello");
    const rejected = await pushRaw(env.server, env.session.credential ?? "", {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "highlight",
      id: HID,
      baseVersion: 1,
      deleted: false,
      clientTime: "2026-01-01T00:00:00.000Z",
      payload: { color: 1, quote: "quoted", prefix: "pre", suffix: "suf", noteId: 123 as unknown as string, extras: {} },
    });
    expect(rejected.results[0]?.status).toBe("rejected");
    expect(rejected.results[0]?.error?.code).toBe("bad_request");
    const accepted = await pushRaw(env.server, env.session.credential ?? "", {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "highlight",
      id: HID,
      baseVersion: 1,
      deleted: false,
      clientTime: "2026-01-01T00:00:00.000Z",
      payload: { color: 1, quote: "quoted", prefix: "pre", suffix: "suf", noteId: HID, extras: {} },
    });
    expect(accepted.results[0]?.status).toBe("applied");
    await env.engine.pull();
    expect(env.engine.recordsFor(BOOK).find((r) => r.kind === "highlight" && r.id === HID)?.payload.noteId).toBe(HID);
    const before = env.server.pushes.length;
    await env.engine.deleteHighlight(BOOK, HID);
    await env.engine.flush();
    const batch = env.server.pushes[before];
    expect(batch?.changes).toHaveLength(2);
    expect(batch?.changes.map((change) => change.id)).toEqual([HID, HID]);
    expect(batch?.changes.map((change) => change.kind)).toEqual(["note", "highlight"]);
    expect(batch?.changes.map((change) => change.deleted)).toEqual([true, true]);
  });

  it("restores a removed highlight and its note (Undo) after and before the delete was pushed", async () => {
    const noteRecord: NoteRecord = {
      id: HID,
      quote: "quoted",
      prefix: "pre",
      suffix: "suf",
      ai: false,
      scope: "passage",
      body: "kept",
      extras: {},
    };
    await env.engine.putHighlight(BOOK, highlight(HID, "quoted"));
    await env.engine.putNote(BOOK, noteRecord);
    await env.engine.flush();

    // Delete reaches the server as tombstones, then Undo puts both back.
    await env.engine.deleteHighlight(BOOK, HID);
    await env.engine.flush();
    expect(env.server.record(BOOK, "highlight", HID)?.deleted).toBe(true);
    expect(env.server.record(BOOK, "note", HID)?.deleted).toBe(true);
    await env.engine.putHighlight(BOOK, highlight(HID, "quoted"));
    await env.engine.putNote(BOOK, noteRecord);
    await env.engine.flush();
    expect(env.server.record(BOOK, "highlight", HID)?.deleted).toBe(false);
    expect(env.server.record(BOOK, "note", HID)?.deleted).toBe(false);
    expect(env.server.record(BOOK, "note", HID)?.payload.body).toBe("kept");

    // Undo before the delete is pushed coalesces into live records: no tombstone leaves the phone.
    const before = env.server.pushes.length;
    await env.engine.deleteHighlight(BOOK, HID);
    await env.engine.putHighlight(BOOK, highlight(HID, "quoted"));
    await env.engine.putNote(BOOK, noteRecord);
    await env.engine.flush();
    const sent = env.server.pushes.slice(before).flatMap((batch) => batch.changes);
    expect(sent.length).toBeGreaterThan(0);
    expect(sent.every((change) => change.deleted === false)).toBe(true);
    expect(env.server.record(BOOK, "highlight", HID)?.deleted).toBe(false);
    expect(env.server.record(BOOK, "note", HID)?.payload.body).toBe("kept");
    const local = env.engine.exportState().records.filter((record) => record.id === HID);
    expect(local.map((record) => record.deleted)).toEqual([false, false]);
  });

  it("rejects a position the device does not own, and debounces its own", async () => {
    await env.transport.registerBook({ sha256: SHA, size: 3, format: "pdf", title: "Book A", filename: "a.pdf", docId: "doc-a" });
    const foreign = await pushRaw(env.server, env.session.credential ?? "", {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "position",
      id: `p_${BOOK}_someone-else`,
      baseVersion: 0,
      deleted: false,
      clientTime: "2026-01-01T00:00:00.000Z",
      payload: {
        bookId: BOOK,
        deviceId: "someone-else",
        locator: { format: "pdf", page: 3 },
        extras: {},
      },
    });
    expect(foreign.results[0]?.status).toBe("rejected");
    expect(foreign.results[0]?.error?.code).toBe("not_owner");

    env.engine.updatePosition(BOOK, { format: "pdf", page: 4, point: { x: 1, y: 2 } });
    await env.clock.advance(1_999);
    expect(env.server.record(BOOK, "position", `p_${BOOK}_phone-1`)).toBeUndefined();
    await env.clock.advance(1);
    const stored = env.server.record(BOOK, "position", `p_${BOOK}_phone-1`);
    expect(stored?.payload.locator).toEqual({ format: "pdf", page: 4, point: { x: 1, y: 2 } });
  });

  it("flushes a position when the app backgrounds", async () => {
    env.engine.updatePosition(BOOK, { format: "epub", cfi: "epubcfi(/6/4!/4/2/1:0)", progression: 0.25 });
    await env.engine.onBackground();
    const stored = env.server.record(BOOK, "position", `p_${BOOK}_phone-1`);
    expect(stored?.payload.locator).toEqual({
      format: "epub",
      cfi: "epubcfi(/6/4!/4/2/1:0)",
      progression: 0.25,
    });
  });

  it("applies the highest-seq position only when the book is opened", async () => {
    env.engine.updatePosition(BOOK, { format: "pdf", page: 2 });
    await env.engine.onBackground();
    const mac = env.server.pairDevice({ deviceId: "mac-1", name: "your Mac", platform: "mac", kind: "mac" });
    const remote = await pushRaw(env.server, mac, {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "position",
      id: `p_${BOOK}_mac-1`,
      baseVersion: 0,
      deleted: false,
      clientTime: "2026-01-01T00:00:02.000Z",
      payload: {
        bookId: BOOK,
        deviceId: "mac-1",
        locator: { format: "pdf", page: 40 },
        extras: {},
      },
    });
    expect(remote.results[0]?.status).toBe("applied");

    await env.engine.pull();
    expect(env.engine.sessionResume(BOOK)).toBeNull();
    const opened = await env.engine.openBook(BOOK, { page: 10 });
    expect(opened?.locator).toEqual({ format: "pdf", page: 40 });
    expect(opened?.deviceName).toBe("your Mac");
    expect(opened?.toast).toBe("Opened where you left off on your Mac · Back to p. 40");
    expect(opened?.toastDurationMs).toBe(POSITION_TOAST_MS);
    expect((await env.engine.openBook(BOOK, { page: 40 }))?.toast).toBeNull();
    expect((await env.engine.openBook(BOOK, { page: 41 }))?.toast).toBeNull();
    expect(env.server.seenRequests.some((request) => request.path.includes("/v1/devices"))).toBe(true);

    const later = await pushRaw(env.server, mac, {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "position",
      id: `p_${BOOK}_mac-1`,
      baseVersion: 0,
      deleted: false,
      clientTime: "2026-01-01T00:00:03.000Z",
      payload: {
        bookId: BOOK,
        deviceId: "mac-1",
        locator: { format: "pdf", page: 80 },
        extras: {},
      },
    });
    expect(later.results[0]?.status).toBe("applied");
    await env.engine.pull();
    expect(env.engine.sessionResume(BOOK)?.locator).toEqual({ format: "pdf", page: 40 });
  });

  it("suppresses an EPUB toast in the same chapter and keeps the full locator", async () => {
    await env.transport.registerBook({ sha256: SHA, size: 3, format: "pdf", title: "Book A", filename: "a.pdf", docId: "doc-a" });
    const mac = env.server.pairDevice({ deviceId: "mac-1", name: "your Mac", platform: "mac", kind: "mac" });
    const cfi = "epubcfi(/6/4!/4/2/1:0)";
    await pushRaw(env.server, mac, {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "position",
      id: `p_${BOOK}_mac-1`,
      baseVersion: 0,
      deleted: false,
      clientTime: "2026-01-01T00:00:02.000Z",
      payload: {
        bookId: BOOK,
        deviceId: "mac-1",
        locator: { format: "epub", cfi, progression: 0.5 },
        extras: {},
      },
    });
    await env.engine.pull();
    const chapter = epubChapterKey(cfi);
    expect((await env.engine.openBook(BOOK, { chapterKey: chapter }))?.toast).toBeNull();
    const other = await env.engine.openBook(BOOK, { chapterKey: "/6/8" });
    expect(other?.toast).toContain("your Mac");
    expect(other?.locator).toEqual({ format: "epub", cfi, progression: 0.5 });
  });

  describe("where the reader left off on another device", () => {
    const line = "Two canine animals, in a time of dearth, may be truly said to struggle.";
    async function placeFrom(deviceId: string, credential: string, extras: JsonObject, locator: JsonObject = { format: "pdf", page: 40 }) {
      const pushed = await pushRaw(env.server, credential, {
        changeId: crypto.randomUUID(), bookId: BOOK, kind: "position", id: `p_${BOOK}_${deviceId}`, baseVersion: 0, deleted: false,
        clientTime: "2026-01-01T00:00:02.000Z", payload: { bookId: BOOK, deviceId, locator, extras },
      });
      expect(pushed.results[0]?.status).toBe("applied");
      await env.engine.pull();
    }
    let mac: string;
    beforeEach(async () => {
      await env.transport.registerBook({ sha256: SHA, size: 3, format: "pdf", title: "Book A", filename: "a.pdf", docId: "doc-a" });
      mac = env.server.pairDevice({ deviceId: "mac-1", name: "Studio", platform: "mac", kind: "mac" });
    });

    it("says when, at which line and how far along this phone was", async () => {
      env.engine.updatePosition(BOOK, { format: "pdf", page: 4 }, { line: `${"word ".repeat(80)}end.`, before: "Just before. ", section: "Chapter 3", fraction: 1 / 3 });
      const read = env.clock.iso();
      await env.engine.onBackground();
      const { extras } = env.server.record(BOOK, "position", `p_${BOOK}_phone-1`)!.payload as { extras: JsonObject };
      expect(extras).toEqual({ read, line: "word ".repeat(60).trim(), before: "Just before. ", section: "Chapter 3", fraction: 0.3333 });
      expect(env.engine.readElsewhere(BOOK)).toBeNull();
    });

    it("knows the last place on another device, once that device says when it was read", async () => {
      await placeFrom("mac-1", mac, {});
      expect(env.engine.readElsewhere(BOOK)).toBeNull();
      await placeFrom("mac-1", mac, { read: "2026-01-01T10:00:00Z", line, section: "Chapter 3", fraction: 0.4 });
      expect(env.engine.readElsewhere(BOOK)).toEqual({
        device: "your Mac", at: Date.parse("2026-01-01T10:00:00Z"), locator: { format: "pdf", page: 40, point: undefined }, line, section: "Chapter 3", fraction: 0.4,
      });
      const tablet = env.server.pairDevice({ deviceId: "tablet-1", name: "Reader phone", platform: "ios", kind: "phone" });
      await placeFrom("tablet-1", tablet, { read: "2026-01-01T11:00:00Z" });
      expect(env.engine.readElsewhere(BOOK)?.device).toBe("your other device");
    });

    it("goes on from the place read last, not from the one that arrived last", async () => {
      const tablet = env.server.pairDevice({ deviceId: "tablet-1", name: "Tablet", platform: "ios", kind: "phone" });
      await placeFrom("tablet-1", tablet, { read: "2026-01-01T11:00:00Z" }, { format: "pdf", page: 60 });
      await placeFrom("mac-1", mac, { read: "2026-01-01T10:00:00Z", line });
      expect((await env.engine.openBook(BOOK, { page: 1 }))?.locator).toMatchObject({ page: 60 });
    });

    it("stays where this phone went on without a connection", async () => {
      await placeFrom("mac-1", mac, { read: "2026-01-01T10:00:00Z", line });
      expect(await env.engine.openBook(BOOK, { page: 50, readAt: Date.parse("2026-01-01T12:00:00Z") })).toBeNull();
      const offer = await env.engine.openBook(BOOK, { page: 50, readAt: Date.parse("2026-01-01T09:00:00Z") });
      expect(offer).toMatchObject({ line, toastLead: "Opened where you left off on your Mac" });
    });

    it("offers the way back from another line of the same chapter", async () => {
      const cfi = "epubcfi(/6/4!)";
      await placeFrom("mac-1", mac, { read: "2026-01-01T10:00:00Z", line }, { format: "epub", cfi });
      expect((await env.engine.openBook(BOOK, { chapterKey: epubChapterKey(cfi), line: "Another line." }))?.toastAction).toBe("Back to /6/4");
      expect((await env.engine.openBook(BOOK, { chapterKey: epubChapterKey(cfi), line }))?.toast).toBeNull();
    });
  });

  it("shows offline until retries have failed for 30s, then error", async () => {
    env.server.offline = true;
    await env.engine.pull();
    expect(env.engine.status().state).toBe("offline");
    await env.clock.advance(ERROR_AFTER_MS - 1);
    expect(env.engine.status().state).toBe("offline");
    await env.clock.advance(1);
    expect(env.engine.status().state).toBe("error");

    env.server.offline = false;
    await env.engine.pull();
    expect(env.engine.status().state).not.toBe("error");
    env.server.offline = true;
    await env.engine.pull();
    await env.clock.advance(20_000);
    expect(env.engine.status().state).toBe("offline");
  });

  it("pulls on foreground and again after 30s", async () => {
    const before = env.server.seenRequests.filter((request) => request.path.includes("/v1/changes?")).length;
    await env.engine.onForeground();
    await env.clock.advance(30_000);
    const pulls = env.server.seenRequests.filter((request) => request.path.includes("/v1/changes?")).length;
    expect(pulls - before).toBeGreaterThanOrEqual(2);
  });

  it("rejects a word id that is not normalizeWord", async () => {
    const id = wordId("  Progeny ");
    if (!id) throw new Error("expected a word id");
    const word: WordRecord = {
      id,
      word: "  Progeny ",
      definition: "offspring",
      learned: false,
      lookups: [],
      extras: { keep: true },
    };
    await env.engine.putWord(BOOK, word);
    await env.engine.flush();
    expect(env.server.record(BOOK, "word", "w_progeny")?.payload.word).toBe("  Progeny ");
    expect(env.server.record(BOOK, "word", "w_progeny")?.payload.lookups).toBeUndefined();

    const rejected = await pushRaw(env.server, env.session.credential ?? "", {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "word",
      id: "w_Progeny",
      baseVersion: 0,
      deleted: false,
      clientTime: "2026-01-01T00:00:00.000Z",
      payload: { word: "Progeny", definition: "x", learned: false, extras: {} },
    });
    expect(rejected.results[0]?.error?.code).toBe("bad_request");
  });

  it("forbids the phone from resolving a conflict", async () => {
    await env.engine.putHighlight(BOOK, highlight(HID, "local-1"));
    await env.engine.flush();
    const mac = env.server.pairDevice({ deviceId: "mac-1", name: "your Mac", platform: "mac", kind: "mac" });
    await pushRaw(env.server, mac, {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "highlight",
      id: HID,
      baseVersion: 1,
      deleted: false,
      clientTime: "2026-01-01T00:00:01.000Z",
      payload: { color: 2, quote: "theirs", prefix: "pre", suffix: "suf", extras: {} },
    });
    await env.engine.putHighlight(BOOK, highlight(HID, "local-2"));
    await env.engine.flush();
    const conflict = env.engine.conflictsFor(BOOK, "highlight", HID);
    expect(conflict).not.toBeNull();
    const response = await env.server.fetch(`http://sync.test/v1/conflicts/${conflict?.conflictId}/resolve`, {
      method: "POST",
      headers: { authorization: `Bearer ${env.session.credential}`, "content-type": "application/json" },
      body: "{}",
    });
    expect(response.status).toBe(403);
  });
});

describe("status model", () => {
  it("is a derived value with five chip states", () => {
    expect(SYNC_STATES).toEqual(["synced", "syncing", "offline", "conflict", "error", "storageFull"]);
    const base = {
      pendingCount: 0,
      conflictCount: 0,
      lastSyncedAt: null,
      inFlight: false,
      failureStartedAt: null,
      storageFull: false,
      pausedBookIds: [] as string[],
      now: 0,
    };
    expect(deriveSyncStatus(base).state).toBe("synced");
    expect(deriveSyncStatus({ ...base, inFlight: true }).state).toBe("syncing");
    expect(deriveSyncStatus({ ...base, pendingCount: 2 }).state).toBe("syncing");
    expect(deriveSyncStatus({ ...base, conflictCount: 1, lastSyncedAt: "2026-01-01T00:00:00.000Z" })).toEqual({
      state: "conflict",
      pendingCount: 0,
      conflictCount: 1,
      pausedBookIds: [],
      lastSyncedAt: "2026-01-01T00:00:00.000Z",
    });
    expect(deriveSyncStatus({ ...base, storageFull: true, conflictCount: 2, pendingCount: 4 }).state).toBe("storageFull");
    expect(
      deriveSyncStatus({ ...base, storageFull: true, failureStartedAt: 0, now: ERROR_AFTER_MS }).state,
    ).toBe("error");
    expect(deriveSyncStatus({ ...base, failureStartedAt: 0, now: ERROR_AFTER_MS - 1 }).state).toBe("offline");
    expect(deriveSyncStatus({ ...base, failureStartedAt: 0, now: ERROR_AFTER_MS, pendingCount: 3, conflictCount: 2 })).toMatchObject({
      state: "error",
      pendingCount: 3,
      conflictCount: 2,
    });
  });
});

describe("blobs", () => {
  it("verifies the sha and falls back to the newest file that has a blob", async () => {
    const server = new MockSyncServer({ serverId: "srv_a" });
    const bytes = new TextEncoder().encode("abc");
    const sha = await sha256Hex(bytes);
    expect(sha).toBe(SHA);
    server.putBlob(sha, bytes);
    const credential = server.pairDevice({ deviceId: "phone-1", name: "your phone", platform: "ios", kind: "phone" });
    const transport = new HttpTransport({
      fetchImpl: (input, init) => server.fetch(input, init),
      baseUrl: () => BASE,
      credential: () => credential,
    });
    await transport.registerBook({ sha256: sha, size: bytes.length, format: "pdf", title: "A", filename: "a.pdf", docId: "doc" });
    const newer = await sha256Hex(new TextEncoder().encode("abcd"));
    await transport.registerBook({ sha256: newer, size: 4, format: "pdf", title: "A", filename: "a.pdf", docId: "doc" });
    const listed = await transport.books();
    const book = listed.books[0];
    if (!book) throw new Error("missing book");
    expect(book.hasBlob).toBe(false);
    const downloaded = await downloadBookBlob(transport, book);
    expect(new TextDecoder().decode(downloaded)).toBe("abc");

    server.putBlob(sha, new TextEncoder().encode("nope"));
    await expect(downloadBookBlob(transport, book)).rejects.toMatchObject({ code: "hash_mismatch" });
  });
});

describe("unpair and library download", () => {
  it("clears credentials and reports unpaired, then can pair again", async () => {
    const env = harness();
    await pair(env);
    await track(env);
    expect(env.engine.isPaired()).toBe(true);
    await env.engine.unpair();
    expect(env.engine.isPaired()).toBe(false);
    expect(env.engine.listedBooks()).toEqual([]);
    expect(await env.credentials.get("readersync.credential")).toBeNull();
    const storage = await env.storage.load();
    expect(storage?.baseUrl).toBeNull();
    expect(storage?.books).toEqual([]);
    env.server.issueToken("tok2");
    await env.engine.pair(qr(BASE, "tok2", env.server.serverId));
    expect(env.engine.isPaired()).toBe(true);
  });

  it("downloads a book file by SHA-256 after listing it", async () => {
    const env = harness();
    const bytes = new TextEncoder().encode("abc");
    env.server.putBlob(SHA, bytes);
    await pair(env);
    await env.transport.registerBook({
      sha256: SHA,
      size: bytes.length,
      format: "pdf",
      title: "Book A",
      filename: "a.pdf",
      docId: "doc-a",
    });
    await env.engine.refreshLibrary();
    const downloaded = await env.engine.downloadBookBytes(BOOK);
    expect(downloaded.sha256).toBe(SHA);
    expect(new TextDecoder().decode(downloaded.bytes)).toBe("abc");
  });

  it("splits more than 500 pending changes into <=500-item batches", async () => {
    const env = harness();
    await pair(env);
    await track(env);
    for (let i = 0; i < 505; i += 1) {
      await env.engine.putHighlight(BOOK, highlight(`h_${i.toString(16).padStart(32, "0")}`, `quote-${i}`));
    }
    const before = env.server.pushes.length;
    await env.engine.flush();
    const batches = env.server.pushes.slice(before);
    expect(batches.length).toBeGreaterThanOrEqual(2);
    expect(batches.every((batch) => batch.changes.length <= 500)).toBe(true);
    expect(env.engine.status().pendingCount).toBe(0);
  });

  it("falls back gracefully in openBook when offline and device name is uncached", async () => {
    const env = harness();
    await pair(env);
    await track(env);
    await env.transport.registerBook({ sha256: SHA, size: 3, format: "pdf", title: "Book A", filename: "a.pdf", docId: "doc-a" });
    const mac = env.server.pairDevice({ deviceId: "mac-offline", name: "Offline Mac", platform: "mac", kind: "mac" });
    const pushed = await pushRaw(env.server, mac, {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "position",
      id: `p_${BOOK}_mac-offline`,
      baseVersion: 0,
      deleted: false,
      clientTime: "2026-01-01T00:00:02.000Z",
      payload: {
        bookId: BOOK,
        deviceId: "mac-offline",
        locator: { format: "pdf", page: 22 },
        extras: {},
      },
    });
    expect(pushed.results[0]?.status).toBe("applied");
    const devices = jest.spyOn(env.transport, "devices").mockRejectedValueOnce(new Error("busy"));
    await env.engine.pull();
    env.server.offline = true;
    const offer = await env.engine.openBook(BOOK, { page: 1 });
    expect(offer?.locator).toEqual({ format: "pdf", page: 22 });
    expect(offer?.deviceName).toBe("another device");

    // What it is, is learned as soon as the server answers, so later it is known offline too.
    env.server.offline = false;
    await env.engine.pull();
    env.server.offline = true;
    expect((await env.engine.openBook(BOOK, { page: 1 }))?.deviceName).toBe("your Mac");
    env.server.offline = false;
    devices.mockClear();
    await env.engine.pull();
    expect(devices).not.toHaveBeenCalled();
  });
});

describe("applyLocalShelf and serialized persist", () => {
  const bookReq = {
    sha256: SHA,
    size: 3,
    format: "pdf",
    title: "Book A",
    filename: "a.pdf",
    docId: "doc-a",
  };

  function note(id: string, body: string): NoteRecord {
    return { id, quote: "q", prefix: "", suffix: "", ai: false, scope: "passage", body, extras: {} };
  }

  function makeDeferred() {
    let resolve!: () => void;
    let reject!: (cause: unknown) => void;
    const promise = new Promise<void>((ok, fail) => {
      resolve = ok;
      reject = fail;
    });
    return { promise, resolve, reject };
  }

  function restartEngine(env: ReturnType<typeof harness>, storageOverride?: SyncStorage) {
    const session = { baseUrl: null as string | null, credential: null as string | null };
    const transport = new HttpTransport({
      fetchImpl: (input, init) => env.server.fetch(input, init),
      baseUrl: () => session.baseUrl,
      credential: () => session.credential,
    });
    return new SyncEngine({
      transport,
      storage: storageOverride ?? env.storage,
      credentials: env.credentials,
      clock: env.clock,
      session,
      device: { deviceId: "phone-1", name: "your phone", platform: "ios", appVersion: "0.0.0" },
    });
  }

  it("delayed Remove then Undo ends live with no tombstone in flight", async () => {
    const base = new MemorySyncStorage();
    const firstSaveGate = makeDeferred();
    let gateRemove = false;
    const storage: SyncStorage = {
      load: () => base.load(),
      save: async (state) => {
        if (gateRemove) {
          gateRemove = false;
          await firstSaveGate.promise;
        }
        await base.save(state);
      },
    };
    const server = new MockSyncServer({ serverId: "srv_a", now: () => "2026-01-01T00:00:00.000Z" });
    const session = { baseUrl: null as string | null, credential: null as string | null };
    const transport = new HttpTransport({
      fetchImpl: (input, init) => server.fetch(input, init),
      baseUrl: () => session.baseUrl,
      credential: () => session.credential,
    });
    const credentials = new MemoryCredentialStore();
    const clock = new FakeClock();
    const engine = new SyncEngine({
      transport,
      storage,
      credentials,
      clock,
      session,
      device: { deviceId: "phone-1", name: "your phone", platform: "ios", appVersion: "0.0.0" },
    });
    server.issueToken("tok");
    await engine.pair(qr(BASE, "tok", server.serverId));
    const h1 = highlight(HID, "Ishmael");
    const n1 = note(HID, "Keep me");
    await engine.applyLocalShelf(BOOK, bookReq, { putHighlights: [h1], putNotes: [n1] });
    await engine.flush();
    const pushesBefore = server.pushes.length;

    // Delay the Remove persist, then immediately Undo before Remove's persist/flush runs.
    gateRemove = true;
    const removeP = engine.applyLocalShelf(BOOK, bookReq, { deleteHighlights: [HID] });
    const undoP = engine.applyLocalShelf(BOOK, bookReq, { putHighlights: [h1], putNotes: [n1] });
    firstSaveGate.resolve();
    await Promise.all([removeP, undoP]);
    await engine.flush();

    const hRec = engine.recordsFor(BOOK).find((r) => r.kind === "highlight" && r.id === HID);
    const nRec = engine.recordsFor(BOOK).find((r) => r.kind === "note" && r.id === HID);
    expect(hRec?.deleted).toBe(false);
    expect(nRec?.deleted).toBe(false);
    const pushedChanges = server.pushes.slice(pushesBefore).flatMap((batch) => batch.changes);
    expect(pushedChanges.some((c) => c.deleted)).toBe(false);
  });

  it("first storage.save rejects then succeeds; after restart record is dirty with newest payload and pushed", async () => {
    const base = new MemorySyncStorage();
    let failOnce = false;
    const storage: SyncStorage = {
      load: () => base.load(),
      save: async (state) => {
        if (failOnce) {
          failOnce = false;
          throw new Error("disk full");
        }
        await base.save(state);
      },
    };
    const env = harness();
    const session = { baseUrl: null as string | null, credential: null as string | null };
    const transport = new HttpTransport({
      fetchImpl: (input, init) => env.server.fetch(input, init),
      baseUrl: () => session.baseUrl,
      credential: () => session.credential,
    });
    const engine = new SyncEngine({
      transport,
      storage,
      credentials: env.credentials,
      clock: env.clock,
      session,
      device: { deviceId: "phone-1", name: "your phone", platform: "ios", appVersion: "0.0.0" },
    });
    env.server.issueToken("tok");
    await engine.pair(qr(BASE, "tok", env.server.serverId));

    failOnce = true;
    await expect(
      engine.applyLocalShelf(BOOK, bookReq, { putNotes: [note(HID, "first-failed")] }),
    ).rejects.toThrow("disk full");
    await engine.applyLocalShelf(BOOK, bookReq, { putNotes: [note(HID, "newest-saved")] });

    const persisted = base.snapshot?.records.find((r) => r.kind === "note" && r.id === HID);
    expect(persisted?.dirty).toBe(true);
    expect(persisted?.payload.body).toBe("newest-saved");

    // Restart fresh engine on the same MemorySyncStorage.
    const restarted = restartEngine(env, base);
    await restarted.start();
    const afterStart = restarted.recordsFor(BOOK).find((r) => r.kind === "note" && r.id === HID);
    expect(afterStart?.dirty).toBe(false);
    expect(afterStart?.payload.body).toBe("newest-saved");
    const pushedBodies = env.server.pushes
      .flatMap((batch) => batch.changes)
      .filter((c) => c.kind === "note" && c.id === HID)
      .map((c) => c.payload.body);
    expect(pushedBodies).toEqual(["newest-saved"]);
  });

  it("older draft save fails, newer saves, restart: only newer is stored and pushed", async () => {
    const base = new MemorySyncStorage();
    let rejectNext = false;
    const storage: SyncStorage = {
      load: () => base.load(),
      save: async (state) => {
        if (rejectNext) {
          rejectNext = false;
          throw new Error("io error");
        }
        await base.save(state);
      },
    };
    const env = harness();
    const session = { baseUrl: null as string | null, credential: null as string | null };
    const transport = new HttpTransport({
      fetchImpl: (input, init) => env.server.fetch(input, init),
      baseUrl: () => session.baseUrl,
      credential: () => session.credential,
    });
    const engine = new SyncEngine({
      transport,
      storage,
      credentials: env.credentials,
      clock: env.clock,
      session,
      device: { deviceId: "phone-1", name: "your phone", platform: "ios", appVersion: "0.0.0" },
    });
    env.server.issueToken("tok");
    await engine.pair(qr(BASE, "tok", env.server.serverId));

    rejectNext = true;
    await expect(
      engine.applyLocalShelf(BOOK, bookReq, { putNotes: [note(HID, "older draft")] }),
    ).rejects.toThrow("io error");
    await engine.applyLocalShelf(BOOK, bookReq, { putNotes: [note(HID, "newer draft")] });

    expect(base.snapshot?.records.find((r) => r.kind === "note" && r.id === HID)?.payload.body).toBe("newer draft");
    expect(base.snapshot?.pending?.changes.map((c) => c.payload.body)).toEqual(["newer draft"]);

    const restarted = restartEngine(env, base);
    await restarted.start();
    const pushedBodies = env.server.pushes
      .flatMap((batch) => batch.changes)
      .filter((c) => c.kind === "note" && c.id === HID)
      .map((c) => c.payload.body);
    expect(pushedBodies).toEqual(["newer draft"]);
  });

  it("dirty h1 plus remote h2 in one book: h2 shows and h1 keeps local", async () => {
    const env = harness();
    await pair(env);
    const h1Local = highlight("h_one", "local edit");
    const h2Remote = highlight("h_two", "from mac");
    // Remote device pushes both an older h1 and a new h2.
    await env.transport.registerBook(bookReq);
    const mac = env.server.pairDevice({ deviceId: "mac-1", name: "Mac", platform: "mac", kind: "mac" });
    await pushRaw(env.server, mac, {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "highlight",
      id: "h_one",
      baseVersion: 0,
      deleted: false,
      clientTime: "2026-01-01T00:00:01.000Z",
      payload: { color: 2, quote: "stale remote", prefix: "", suffix: "", rects: [], extras: {} },
    });
    await pushRaw(env.server, mac, {
      changeId: crypto.randomUUID(),
      bookId: BOOK,
      kind: "highlight",
      id: "h_two",
      baseVersion: 0,
      deleted: false,
      clientTime: "2026-01-01T00:00:02.000Z",
      payload: { color: 3, quote: h2Remote.quote, prefix: "pre", suffix: "suf", rects: [], extras: {} },
    });

    await env.engine.applyLocalShelf(BOOK, bookReq, { putHighlights: [h1Local] });
    await env.engine.pull();

    const merged = mergeSyncRecords(
      { lastColor: 1, highlights: [h1Local], notes: [] },
      env.engine.recordsFor(BOOK),
    );
    expect(merged.highlights.find((h) => h.id === "h_one")?.quote).toBe("local edit");
    expect(merged.highlights.find((h) => h.id === "h_two")?.quote).toBe("from mac");
  });

  it("applyLocalShelf before start() resolves keeps the op present and dirty with loaded state intact", async () => {
    const env = harness();
    await pair(env);
    const existingHighlight = highlight("h_existing", "already synced");
    await env.engine.applyLocalShelf(BOOK, bookReq, { putHighlights: [existingHighlight] });
    await env.engine.flush();
    expect(env.storage.snapshot?.records.find((r) => r.id === "h_existing")?.dirty).toBe(false);

    // Pause storage.load() on a restarted engine and call applyLocalShelf while start() is still loading.
    const loadGate = makeDeferred();
    const gatedStorage: SyncStorage = {
      load: async () => {
        await loadGate.promise;
        return env.storage.load();
      },
      save: (state) => env.storage.save(state),
    };
    const restarted = restartEngine(env, gatedStorage);
    env.server.offline = true;
    const starting = restarted.start();
    const preStartOp = restarted.applyLocalShelf(BOOK, bookReq, { putNotes: [note("h_existing", "before start")] });
    loadGate.resolve();
    await Promise.all([starting, preStartOp]);

    const records = restarted.recordsFor(BOOK);
    expect(records.find((r) => r.kind === "highlight" && r.id === "h_existing")?.payload.quote).toBe("already synced");
    const newNote = records.find((r) => r.kind === "note" && r.id === "h_existing");
    expect(newNote?.dirty).toBe(true);
    expect(newNote?.payload.body).toBe("before start");
    expect(env.storage.snapshot?.records.find((r) => r.kind === "note" && r.id === "h_existing")?.dirty).toBe(true);
    expect(env.storage.snapshot?.records.find((r) => r.kind === "highlight" && r.id === "h_existing")?.payload.quote).toBe(
      "already synced",
    );
  });

  it("slowed first of two persist() calls serializes saves so the newest snapshot is written last", async () => {
    const base = new MemorySyncStorage();
    const firstGate = makeDeferred();
    const saveOrder: string[] = [];
    let callCount = 0;
    const storage: SyncStorage = {
      load: () => base.load(),
      save: async (state: PersistedSync) => {
        callCount += 1;
        const body = String(state.records.find((r) => r.kind === "note" && r.id === HID)?.payload.body ?? "none");
        if (callCount === 2) {
          // Call 1 is pair(); call 2 is the first applyLocalShelf persist — hold it open.
          await firstGate.promise;
        }
        saveOrder.push(body);
        await base.save(state);
      },
    };
    const env = harness();
    const session = { baseUrl: null as string | null, credential: null as string | null };
    const transport = new HttpTransport({
      fetchImpl: (input, init) => env.server.fetch(input, init),
      baseUrl: () => session.baseUrl,
      credential: () => session.credential,
    });
    const engine = new SyncEngine({
      transport,
      storage,
      credentials: env.credentials,
      clock: env.clock,
      session,
      device: { deviceId: "phone-1", name: "your phone", platform: "ios", appVersion: "0.0.0" },
    });
    env.server.issueToken("tok");
    await engine.pair(qr(BASE, "tok", env.server.serverId));

    const first = engine.applyLocalShelf(BOOK, bookReq, { putNotes: [note(HID, "snapshot-1")] });
    // Yield a microtask so save #1 starts and blocks on firstGate.
    await Promise.resolve();
    const second = engine.applyLocalShelf(BOOK, bookReq, { putNotes: [note(HID, "snapshot-2")] });
    await Promise.resolve();
    // Save #2 must not overtake save #1 while save #1 is in flight.
    expect(saveOrder).toEqual(["none"]);

    firstGate.resolve();
    await Promise.all([first, second]);

    expect(saveOrder.slice(1)).toEqual(["snapshot-1", "snapshot-2"]);
    expect(base.snapshot?.records.find((r) => r.kind === "note" && r.id === HID)?.payload.body).toBe("snapshot-2");
  });

  it("preserves Mac sidecar highlight.noteId and note.highlightId across payload round-trips", () => {
    const hl: HighlightRecord = {
      ...highlight(HID, "linked quote"),
      noteId: "n_linked",
    };
    const hlPayload = highlightToPayload(hl);
    expect(hlPayload.noteId).toBe("n_linked");
    expect(highlightFromPayload(HID, hlPayload)?.noteId).toBe("n_linked");

    const nt: NoteRecord = {
      id: "n_linked",
      quote: "linked quote",
      prefix: "pre",
      suffix: "suf",
      ai: false,
      scope: "passage",
      body: "note body",
      highlightId: HID,
      extras: {},
    };
    const ntPayload = noteToPayload(nt);
    expect(ntPayload.highlightId).toBe(HID);
    expect(noteFromPayload("n_linked", ntPayload)?.highlightId).toBe(HID);
  });

  it("treats two tombstones as equal in sameRecord regardless of payload shape", () => {
    expect(sameRecord({ deleted: true, payload: null }, { deleted: true, payload: { extras: {} } })).toBe(true);
    expect(sameRecord({ deleted: true, payload: { extras: { a: 1 } } }, { deleted: true, payload: { extras: {} } })).toBe(true);
    expect(sameRecord({ deleted: true, payload: null }, { deleted: false, payload: null })).toBe(false);
  });

  it("types RegisterBookResponse.book as an Envelope", async () => {
    const env = harness();
    env.server.issueToken("tok");
    await env.engine.pair(qr(BASE, "tok", env.server.serverId));
    const response = await env.transport.registerBook(bookReq);
    expect(response.book.kind).toBe("book");
    expect(response.book.bookId).toBe(response.bookId);
    expect(response.book.payload.title).toBe(bookReq.title);
  });
});
