#!/usr/bin/env -S npx tsx
/**
 * Real two-client end-to-end sync scenario (spec §7.6):
 *   - Mac client: real Swift `ReaderSync` (`SyncEngine` + `SyncStore` + `URLSessionSyncTransport`)
 *     driven via the `ReaderSyncDriver` executable over stdin/stdout JSON-RPC lines.
 *   - Phone client: real TypeScript `SyncEngine` (`apps/mobile/src/sync/engine.ts`) +
 *     `HttpTransport` (`apps/mobile/src/sync/transport.ts`) over real HTTP `fetch`.
 *   - Server: running `fake-sync-server.ts` on 127.0.0.1 with `FAKE_VALIDATE=1`.
 *
 * Deterministic, zero fixed sleeps, bounded per-command timeouts.
 */

import assert from "node:assert/strict";
import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import readline from "node:readline";
import { FakeClock } from "../src/sync/clock";
import { MemoryCredentialStore } from "../src/sync/credentials";
import { SyncEngine } from "../src/sync/engine";
import { highlightFromPayload, noteFromPayload, wordFromPayload } from "../src/sync/payload";
import { MemorySyncStorage } from "../src/sync/storage";
import { HttpTransport } from "../src/sync/transport";
import type { HighlightRecord, NoteRecord } from "../src/contract/types";

interface CliOptions {
  baseUrl: string;
  macDriverBin: string;
  scratchDir: string;
}

interface DriverReply {
  ok: boolean;
  ready?: boolean;
  deviceId?: string;
  result?: Record<string, unknown>;
  error?: string;
}

function parseArgs(argv: string[]): CliOptions {
  let baseUrl = "";
  let macDriverBin = "";
  let scratchDir = "";
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--url" && i + 1 < argv.length) {
      baseUrl = argv[++i];
    } else if (arg === "--mac-driver" && i + 1 < argv.length) {
      macDriverBin = argv[++i];
    } else if (arg === "--scratch" && i + 1 < argv.length) {
      scratchDir = argv[++i];
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }
  if (!baseUrl || !macDriverBin || !scratchDir) {
    throw new Error("Usage: synce2e-scenario.ts --url <http://127.0.0.1:PORT/v1/reader> --mac-driver <bin> --scratch <dir>");
  }
  return { baseUrl: baseUrl.replace(/\/+$/, ""), macDriverBin, scratchDir };
}

class MacDriverClient {
  private readonly proc: ChildProcessWithoutNullStreams;
  private readonly lineQueue: string[] = [];
  private readonly waiters: ((line: string) => void)[] = [];
  private readonly stderrChunks: string[] = [];
  private exited = false;
  private exitInfo = "";

  constructor(bin: string, baseUrl: string, storeDir: string) {
    this.proc = spawn(bin, ["--url", baseUrl, "--dir", storeDir, "--device-name", "TwoClient Mac"], {
      stdio: ["pipe", "pipe", "pipe"],
    });
    const rl = readline.createInterface({ input: this.proc.stdout });
    rl.on("line", (line) => {
      const waiter = this.waiters.shift();
      if (waiter) waiter(line);
      else this.lineQueue.push(line);
    });
    this.proc.stderr.on("data", (chunk: Uint8Array) => {
      this.stderrChunks.push(new TextDecoder().decode(chunk));
    });
    this.proc.on("exit", (code, signal) => {
      this.exited = true;
      this.exitInfo = `code=${code ?? "null"} signal=${signal ?? "null"} stderr=${this.stderrChunks.join("")}`;
    });
  }

  private nextLine(timeoutMs = 15_000): Promise<string> {
    const queued = this.lineQueue.shift();
    if (queued !== undefined) return Promise.resolve(queued);
    if (this.exited) return Promise.reject(new Error(`ReaderSyncDriver exited prematurely: ${this.exitInfo}`));
    return new Promise<string>((resolve, reject) => {
      const timer = setTimeout(() => {
        const idx = this.waiters.indexOf(onLine);
        if (idx >= 0) this.waiters.splice(idx, 1);
        reject(new Error(`Timed out waiting for ReaderSyncDriver after ${timeoutMs}ms (stderr=${this.stderrChunks.join("")})`));
      }, timeoutMs);
      const onLine = (line: string) => {
        clearTimeout(timer);
        resolve(line);
      };
      this.waiters.push(onLine);
    });
  }

  async waitReady(): Promise<{ deviceId: string }> {
    const raw = await this.nextLine();
    const reply = JSON.parse(raw) as DriverReply;
    assert.equal(reply.ok, true, `Mac driver failed to start: ${reply.error ?? raw}`);
    assert.equal(reply.ready, true, `Unexpected ready payload: ${raw}`);
    assert.ok(typeof reply.deviceId === "string" && reply.deviceId.length > 0, "Mac driver missing deviceId");
    return { deviceId: reply.deviceId };
  }

  async call(cmd: string, payload: Record<string, unknown> = {}): Promise<Record<string, unknown>> {
    const message = `${JSON.stringify({ cmd, ...payload })}\n`;
    this.proc.stdin.write(message);
    const raw = await this.nextLine();
    const reply = JSON.parse(raw) as DriverReply;
    if (!reply.ok) {
      throw new Error(`Mac driver cmd=${cmd} failed: ${reply.error ?? raw}`);
    }
    return reply.result ?? {};
  }

  async close(): Promise<void> {
    if (!this.exited) {
      try {
        await this.call("quit");
      } catch {
        // Ignore if already shutting down.
      }
      await new Promise<void>((resolve) => {
        if (this.exited) {
          resolve();
          return;
        }
        const timer = setTimeout(() => {
          this.proc.kill("SIGKILL");
          resolve();
        }, 5_000);
        this.proc.once("exit", () => {
          clearTimeout(timer);
          resolve();
        });
      });
    }
  }
}

function sha256Hex(bytes: Uint8Array): string {
  return createHash("sha256").update(bytes).digest("hex");
}

function makeMinimalPdfBytes(label: string): Uint8Array {
  const text = `%PDF-1.4\n% Reader synce2e fixture: ${label}\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n2 0 obj\n<< /Type /Pages /Kids [] /Count 0 >>\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%EOF\n`;
  return new TextEncoder().encode(text);
}

async function adminPost(origin: string, adminPath: string, body?: Record<string, unknown>): Promise<Record<string, unknown>> {
  const resp = await fetch(`${origin}${adminPath}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: body ? JSON.stringify(body) : "{}",
  });
  assert.equal(resp.status, 200, `Admin POST ${adminPath} returned ${resp.status}`);
  return (await resp.json()) as Record<string, unknown>;
}

async function adminGet(origin: string, adminPath: string): Promise<Record<string, unknown>> {
  const resp = await fetch(`${origin}${adminPath}`);
  assert.equal(resp.status, 200, `Admin GET ${adminPath} returned ${resp.status}`);
  return (await resp.json()) as Record<string, unknown>;
}

function logStep(step: string): void {
  process.stdout.write(`[synce2e] ${step}\n`);
}

async function main(): Promise<void> {
  const opts = parseArgs(process.argv.slice(2));
  const origin = new URL(opts.baseUrl).origin;
  const macStoreDir = path.join(opts.scratchDir, "mac-store");
  const booksDir = path.join(opts.scratchDir, "books");
  fs.mkdirSync(macStoreDir, { recursive: true });
  fs.mkdirSync(booksDir, { recursive: true });

  // Prepare deterministic test books and record their initial SHA-256 hashes (spec §4).
  const book1Path = path.join(booksDir, "BeginningOfInfinity.pdf");
  const book1Bytes = makeMinimalPdfBytes("book-1-primary");
  fs.writeFileSync(book1Path, book1Bytes);
  const book1Sha = sha256Hex(book1Bytes);

  const book2Path = path.join(booksDir, "SecondBook.pdf");
  const book2Bytes = makeMinimalPdfBytes("book-2-storage-full-mac");
  fs.writeFileSync(book2Path, book2Bytes);
  const book2Sha = sha256Hex(book2Bytes);

  const book3Bytes = makeMinimalPdfBytes("book-3-storage-full-phone");
  const book3Sha = sha256Hex(book3Bytes);

  // Start real Swift Mac SyncEngine driver and real TS Phone SyncEngine.
  const mac = new MacDriverClient(opts.macDriverBin, opts.baseUrl, macStoreDir);
  const phoneSession = { baseUrl: null as string | null, credential: null as string | null };
  const phoneClock = new FakeClock(Date.parse("2026-11-28T12:00:00.000Z"));
  const phoneTransport = new HttpTransport({
    baseUrl: () => phoneSession.baseUrl,
    credential: () => phoneSession.credential,
  });
  const phone = new SyncEngine({
    transport: phoneTransport,
    storage: new MemorySyncStorage(),
    credentials: new MemoryCredentialStore(),
    clock: phoneClock,
    session: phoneSession,
    device: {
      deviceId: "phone-synce2e-1",
      name: "TwoClient Phone",
      platform: "android",
      appVersion: "1.0.0-synce2e",
    },
  });

  try {
    await mac.waitReady();

    // 1. Pair both clients.
    logStep("1/7 Pair Mac and Phone via v=2 QR over HTTP");
    const macPair = await mac.call("pair");
    assert.equal(macPair.kind, "mac", "Mac should pair with kind=mac");
    assert.equal(macPair.isPaired, true, "Mac should report isPaired=true");

    const issuedQr = await mac.call("issuePhoneQR");
    assert.equal(typeof issuedQr.qr, "string");
    const phoneRedeem = await phone.pair(issuedQr.qr as string);
    assert.equal(phoneRedeem.kind, "phone", "Phone should pair with kind=phone");
    assert.equal(phone.isPaired(), true, "Phone should report isPaired()=true");
    assert.equal(phone.origin(), opts.baseUrl, "Phone origin should match fake server base URL");

    const devicesResult = await mac.call("devices");
    const devices = devicesResult.devices as { deviceId: string; kind: string }[];
    assert.ok(devices.some((d) => d.kind === "mac"), "Mac device should appear in /v1/devices");
    assert.ok(devices.some((d) => d.deviceId === "phone-synce2e-1" && d.kind === "phone"), "Phone device should appear in /v1/devices");

    // 2. Mac registers a book and pushes highlights, notes, words, lookup, and position.
    logStep("2/7 Mac registers book and pushes highlights, notes, words, lookup, and position");
    const initialHighlights = [
      {
        id: "h_shared_1",
        color: 2,
        page: 1,
        quote: "Good explanations are hard to vary.",
        prefix: "David Deutsch argues: ",
        suffix: " That criterion drives progress.",
        rects: [[72, 640, 310, 654]],
        extras: { origin: "mac", tag: "epistemology" },
      },
      {
        id: "h_linked_2",
        color: 3,
        page: 2,
        quote: "Problems are inevitable and soluble.",
        prefix: "Chapter 3: ",
        suffix: " Optimism follows.",
        noteId: "n_linked_2",
        extras: {},
      },
    ];
    const initialNotes = [
      {
        id: "n_delete_me",
        page: 1,
        quote: "Good explanations are hard to vary.",
        prefix: "David Deutsch argues: ",
        suffix: " That criterion drives progress.",
        ai: false,
        scope: "passage",
        body: "Mac standalone note to be deleted in step 5",
        extras: { noteTag: "deletable" },
      },
      {
        id: "n_linked_2",
        page: 2,
        quote: "Problems are inevitable and soluble.",
        prefix: "Chapter 3: ",
        suffix: " Optimism follows.",
        ai: false,
        scope: "passage",
        body: "Linked note from Mac",
        extras: {},
      },
    ];
    const initialWords = [
      {
        id: "w_epistemology",
        word: "Epistemology",
        definition: "The theory of knowledge, especially regarding its methods and validity.",
        explanation: "How good explanations grow through conjecture and criticism.",
        explanationProvider: "openai",
        pronunciation: "ih-pis-tuh-MOL-uh-jee",
        partOfSpeech: "noun",
        learned: false,
        extras: { chapter: 1 },
        lookups: [
          {
            id: "l_epistemology_1",
            page: 1,
            quote: "Epistemology",
            prefix: "In ",
            suffix: ", we ask what makes knowledge reliable.",
            sentence: "In Epistemology, we ask what makes knowledge reliable.",
            date: "2026-11-28T12:00:00Z",
            extras: { source: "mac" },
          },
        ],
      },
    ];
    const initialLocator = { format: "pdf", page: 3, point: { x: 72, y: 640 } };
    const macPlace = { read: "2026-11-28T11:00:00Z", line: "Problems are inevitable and soluble.", section: "Optimism", fraction: 0.3 };

    const sync1 = await mac.call("sync", {
      snapshot: {
        filePath: book1Path,
        format: "pdf",
        title: "The Beginning of Infinity",
        docId: "doc-boi-synce2e",
        highlights: initialHighlights,
        notes: initialNotes,
        words: initialWords,
        locator: initialLocator,
        place: macPlace,
      },
    });
    const book1Id = sync1.bookId as string;
    assert.equal(book1Id, `sha256:${book1Sha}`, "bookId should match sha256:<hex>");
    // Mirror SyncController: project pulled records into the open book session after sync.
    await mac.call("pendingProjections", { bookId: book1Id });

    const head1 = await mac.call("headBlob", { sha256: book1Sha });
    assert.equal(head1.complete, true, "Mac should have uploaded book 1 blob");

    // 3. Phone pulls them, and every record equals what the Mac sent.
    logStep("3/7 Phone pulls book + records and verifies exact equality with Mac");
    await phone.pull();

    const downloaded = await phone.downloadBookBytes(book1Id);
    assert.equal(downloaded.sha256, book1Sha, "Phone downloaded book SHA-256 must match Mac");
    assert.deepEqual(Array.from(downloaded.bytes), Array.from(book1Bytes), "Phone downloaded book bytes must match Mac");

    const phoneRecords = phone.recordsFor(book1Id);
    const findPhoneRecord = (kind: string, id: string) => {
      const rec = phoneRecords.find((r) => r.kind === kind && r.id === id);
      assert.ok(rec, `Phone missing pulled record (${kind}, ${id})`);
      return rec;
    };

    const pH1Raw = findPhoneRecord("highlight", "h_shared_1");
    assert.equal(pH1Raw.deleted, false);
    const pH1 = highlightFromPayload(pH1Raw.id, pH1Raw.payload);
    assert.ok(pH1, "Phone should decode h_shared_1");
    assert.equal(pH1.color, 2);
    assert.equal(pH1.page, 1);
    assert.equal(pH1.quote, "Good explanations are hard to vary.");
    assert.equal(pH1.prefix, "David Deutsch argues: ");
    assert.equal(pH1.suffix, " That criterion drives progress.");
    assert.deepEqual(pH1.rects, [[72, 640, 310, 654]]);
    assert.deepEqual(pH1.extras, { origin: "mac", tag: "epistemology" });

    const pH2Raw = findPhoneRecord("highlight", "h_linked_2");
    const pH2 = highlightFromPayload(pH2Raw.id, pH2Raw.payload);
    assert.ok(pH2, "Phone should decode h_linked_2");
    assert.equal(pH2.color, 3);
    assert.equal(pH2.page, 2);
    assert.equal(pH2.quote, "Problems are inevitable and soluble.");
    assert.equal(pH2Raw.payload.noteId, "n_linked_2");

    const pN1Raw = findPhoneRecord("note", "n_delete_me");
    const pN1 = noteFromPayload(pN1Raw.id, pN1Raw.payload);
    assert.ok(pN1, "Phone should decode n_delete_me");
    assert.equal(pN1.body, "Mac standalone note to be deleted in step 5");
    assert.equal(pN1.page, 1);
    assert.equal(pN1.ai, false);
    assert.equal(pN1.scope, "passage");
    assert.deepEqual(pN1.extras, { noteTag: "deletable" });

    const pN2Raw = findPhoneRecord("note", "n_linked_2");
    const pN2 = noteFromPayload(pN2Raw.id, pN2Raw.payload);
    assert.ok(pN2, "Phone should decode n_linked_2");
    assert.equal(pN2.body, "Linked note from Mac");
    assert.equal(pN2Raw.payload.highlightId, "h_linked_2");

    const pWordRaw = findPhoneRecord("word", "w_epistemology");
    const pWord = wordFromPayload(pWordRaw.id, pWordRaw.payload);
    assert.ok(pWord, "Phone should decode w_epistemology");
    assert.equal(pWord.word, "Epistemology");
    assert.equal(pWord.definition, "The theory of knowledge, especially regarding its methods and validity.");
    assert.equal(pWord.explanation, "How good explanations grow through conjecture and criticism.");
    assert.equal(pWord.explanationProvider, "openai");
    assert.equal(pWord.pronunciation, "ih-pis-tuh-MOL-uh-jee");
    assert.equal(pWord.partOfSpeech, "noun");
    assert.equal(pWord.learned, false);
    assert.deepEqual(pWord.extras, { chapter: 1 });

    const pLookupRaw = findPhoneRecord("lookup", "l_epistemology_1");
    assert.equal(pLookupRaw.payload.wordId, "w_epistemology");
    assert.equal(pLookupRaw.payload.page, 1);
    assert.equal(pLookupRaw.payload.quote, "Epistemology");
    assert.equal(pLookupRaw.payload.sentence, "In Epistemology, we ask what makes knowledge reliable.");
    assert.equal(pLookupRaw.payload.date, "2026-11-28T12:00:00Z");
    assert.deepEqual(pLookupRaw.payload.extras, { source: "mac" });

    const pPos = phone.latestPosition(book1Id);
    assert.ok(pPos, "Phone should have pulled Mac reading position");
    assert.deepEqual(pPos.payload.locator, { format: "pdf", page: 3, point: { x: 72, y: 640 } });
    const { read, ...macLine } = macPlace;
    assert.deepEqual(phone.readElsewhere(book1Id), { device: "your Mac", at: Date.parse(read), locator: initialLocator, before: undefined, ...macLine });

    // The phone goes on in the book, and the Mac hears where.
    phone.updatePosition(book1Id, { format: "pdf", page: 5 }, { line: "Optimism follows.", section: "Optimism", fraction: 0.5 });
    await phone.onBackground();
    await mac.call("sync", {});
    const macRows = (await mac.call("records", { bookId: book1Id })).records as { kind: string; id: string; payload: { locator: unknown; extras: { line?: string; read?: string } } }[];
    const heard = macRows.find((row) => row.kind === "position" && row.payload.extras.line === "Optimism follows.");
    assert.ok(heard, "Mac should have pulled the phone's place");
    assert.deepEqual(heard.payload.locator, { format: "pdf", page: 5 });
    assert.ok(Math.abs(Date.parse(heard.payload.extras.read ?? "") - phoneClock.now()) < 1_000, "The phone says when it was read");

    // 4. Phone edits a highlight while Mac edits the same one -> conflict reported on both sides.
    logStep("4/7 Concurrent highlight edit by Mac and Phone -> conflict reported on both sides");
    const macEditedHighlights = [
      { ...initialHighlights[0], color: 4, quote: "Mac edited highlight" },
      initialHighlights[1],
    ];
    await mac.call("sync", {
      snapshot: {
        filePath: book1Path,
        format: "pdf",
        title: "The Beginning of Infinity",
        docId: "doc-boi-synce2e",
        highlights: macEditedHighlights,
        notes: initialNotes,
        words: initialWords,
        locator: initialLocator,
      },
    });

    const phoneEditedH1: HighlightRecord = {
      ...pH1,
      color: 5,
      quote: "Phone edited highlight",
    };
    await phone.putHighlight(book1Id, phoneEditedH1);
    await phone.flush();

    const phoneConflict = phone.conflictsFor(book1Id, "highlight", "h_shared_1");
    assert.ok(phoneConflict, "Phone should report an open conflict on h_shared_1");
    assert.equal(phone.status().state, "conflict", "Phone status chip should be 'conflict'");
    assert.equal(phoneConflict.sides.length, 2, "Phone conflict should carry both sides");

    const macAfterConflict = await mac.call("sync");
    const macConflicts = macAfterConflict.conflicts as { conflictId: string; kind: string; id: string; sides: unknown[] }[];
    const macConflict = macConflicts.find((c) => c.kind === "highlight" && c.id === "h_shared_1");
    assert.ok(macConflict, "Mac should report an open conflict on h_shared_1");
    assert.equal(macConflict.conflictId, phoneConflict.conflictId, "Both clients should report the same conflictId");
    assert.equal(macConflict.sides.length, 2, "Mac conflict should carry both sides");
    assert.equal((macAfterConflict.status as { state: string }).state, "conflict", "Mac status chip should be 'conflict'");

    // Resolve on Mac so subsequent steps start with a clean conflict-free chip state.
    const resolved = await mac.call("resolve", { conflictId: macConflict.conflictId, choice: "keepMac" });
    assert.equal((resolved.conflicts as unknown[]).length, 0, "Mac conflict list should clear after resolve");
    await mac.call("pendingProjections", { bookId: book1Id });
    await phone.pull();
    assert.equal(phone.openConflicts().length, 0, "Phone conflict badge should clear after Mac resolves");

    // 5. Mac deletes a note -> deletion reaches the phone and does not come back.
    logStep("5/7 Mac deletes note -> deletion reaches phone and never comes back");
    const notesAfterDelete = initialNotes.filter((n) => n.id !== "n_delete_me");
    await mac.call("sync", {
      snapshot: {
        filePath: book1Path,
        format: "pdf",
        title: "The Beginning of Infinity",
        docId: "doc-boi-synce2e",
        highlights: macEditedHighlights,
        notes: notesAfterDelete,
        words: initialWords,
        locator: initialLocator,
      },
    });
    await phone.pull();

    const deletedOnPhone = phone.recordsFor(book1Id).find((r) => r.kind === "note" && r.id === "n_delete_me");
    assert.ok(deletedOnPhone, "Phone should keep tombstone record for deleted note");
    assert.equal(deletedOnPhone.deleted, true, "Deleted note must be marked deleted=true on phone");

    // Round-trip sync both sides again to confirm deletion never resurrects.
    await phone.flush();
    await phone.pull();
    await mac.call("sync", {
      snapshot: {
        filePath: book1Path,
        format: "pdf",
        title: "The Beginning of Infinity",
        docId: "doc-boi-synce2e",
        highlights: macEditedHighlights,
        notes: notesAfterDelete,
        words: initialWords,
        locator: initialLocator,
      },
    });
    await phone.pull();

    const stillDeletedOnPhone = phone.recordsFor(book1Id).find((r) => r.kind === "note" && r.id === "n_delete_me");
    assert.equal(stillDeletedOnPhone?.deleted, true, "Deleted note must stay deleted on phone after re-sync");
    const macRecordsAfterDelete = (await mac.call("records", { bookId: book1Id })).records as {
      kind: string;
      id: string;
      deleted: boolean;
    }[];
    const stillDeletedOnMac = macRecordsAfterDelete.find((r) => r.kind === "note" && r.id === "n_delete_me");
    assert.equal(stillDeletedOnMac?.deleted, true, "Deleted note must stay deleted on Mac after re-sync");

    // 6. Phone goes offline, edits, comes back online -> changes are pushed and reach Mac.
    logStep("6/7 Phone goes offline, edits, reconnects -> changes push and reach Mac");
    await adminPost(origin, "/_admin/faults", { offline: true });

    const offlineNewNote: NoteRecord = {
      id: "n_phone_offline",
      page: 2,
      quote: "Problems are inevitable and soluble.",
      prefix: "Chapter 3: ",
      suffix: " Optimism follows.",
      ai: false,
      scope: "passage",
      body: "Created on phone while offline",
      extras: { offline: true },
    };
    const offlineEditedNote: NoteRecord = {
      ...pN2,
      body: "Linked note edited on phone while offline",
    };
    await phone.putNote(book1Id, offlineNewNote);
    await phone.putNote(book1Id, offlineEditedNote);
    await phone.flush();

    const offlineState = phone.exportState();
    const queuedCount = (offlineState.inflight?.changes.length ?? 0) + (offlineState.pending?.changes.length ?? 0);
    assert.ok(queuedCount >= 2, `Expected >=2 queued offline changes on phone, got ${queuedCount}`);
    assert.notEqual(offlineState.failureStartedAt, null, "Phone should record failureStartedAt while offline");

    // Reconnect and flush via retryNow().
    await adminPost(origin, "/_admin/faults", { offline: false });
    await phone.retryNow();

    const onlineState = phone.exportState();
    assert.equal(onlineState.inflight, null, "Phone inflight outbox should drain on reconnect");
    assert.equal(onlineState.pending, null, "Phone pending outbox should drain on reconnect");
    assert.equal(onlineState.failureStartedAt, null, "Phone failureStartedAt should clear on reconnect");

    // Mac pulls and sees both offline phone edits.
    await mac.call("sync");
    const macPending = (await mac.call("pendingProjections", { bookId: book1Id })).records as {
      kind: string;
      id: string;
      deleted: boolean;
      payload: Record<string, unknown> | null;
    }[];
    assert.ok(
      macPending.some((r) => r.kind === "note" && r.id === "n_phone_offline" && r.payload?.body === "Created on phone while offline"),
      "Mac pendingProjections should surface offline note from phone",
    );
    const macRecordsAfterOffline = (await mac.call("records", { bookId: book1Id })).records as {
      kind: string;
      id: string;
      deleted: boolean;
      payload: Record<string, unknown> | null;
    }[];
    const macNewNote = macRecordsAfterOffline.find((r) => r.kind === "note" && r.id === "n_phone_offline");
    assert.ok(macNewNote, "Mac should receive note created while phone was offline");
    assert.equal(macNewNote.deleted, false);
    assert.equal(macNewNote.payload?.body, "Created on phone while offline");
    assert.deepEqual(macNewNote.payload?.extras, { offline: true });

    const macUpdatedLinked = macRecordsAfterOffline.find((r) => r.kind === "note" && r.id === "n_linked_2");
    assert.equal(macUpdatedLinked?.payload?.body, "Linked note edited on phone while offline");

    // 7. Server returns "storage full" -> both sides surface it.
    logStep("7/7 Server injects storage full (HTTP 507) -> both Mac and Phone surface storageFull");
    await adminPost(origin, "/_admin/faults", { diskFull: true, fullCode: "disk_full" });

    // Mac registers & attempts upload of book 2 (with a note to confirm record sync still works).
    const macFullResult = await mac.call("sync", {
      snapshot: {
        filePath: book2Path,
        format: "pdf",
        title: "Storage Full Book Mac",
        docId: "doc-full-mac",
        highlights: [],
        notes: [
          {
            id: "n_under_disk_full",
            page: 1,
            quote: "Records keep syncing when storage is full",
            prefix: "",
            suffix: "",
            ai: false,
            scope: "passage",
            body: "Synced despite HTTP 507",
            extras: {},
          },
        ],
        words: [],
        locator: { format: "pdf", page: 1 },
      },
    });
    const macFullStatus = macFullResult.status as { state: string; waitingBookCount: number; waitingBooks: { sha256: string }[] };
    assert.equal(macFullStatus.state, "storageFull", "Mac should surface storageFull status");
    assert.equal(macFullStatus.waitingBookCount, 1, "Mac should track 1 waiting book");
    assert.ok(macFullStatus.waitingBooks.some((b) => b.sha256 === book2Sha), "Mac waitingBooks should include book2");

    // Phone pulls and sees the note pushed under disk_full (record sync must not be blocked).
    await phone.pull();
    const book2Id = macFullResult.bookId as string;
    const noteUnderFull = phone.recordsFor(book2Id).find((r) => r.kind === "note" && r.id === "n_under_disk_full");
    assert.equal(noteUnderFull?.payload.body, "Synced despite HTTP 507");

    // Phone attempts blob upload of book 3 -> paused + status storageFull.
    const book3Id = await phone.trackBook({
      sha256: book3Sha,
      size: book3Bytes.byteLength,
      format: "pdf",
      title: "Storage Full Book Phone",
      filename: "Book3.pdf",
    });
    const uploadOutcome = await phone.uploadBook(book3Id, book3Bytes);
    assert.equal(uploadOutcome, "paused", "Phone uploadBook should pause on HTTP 507");
    assert.equal(phone.status().state, "storageFull", "Phone should surface storageFull status");
    assert.ok(phone.status().pausedBookIds.includes(book3Id), "Phone pausedBookIds should include book3");

    // Clear diskFull and confirm both sides recover cleanly.
    await adminPost(origin, "/_admin/faults", { diskFull: false });
    await phone.recheckStorage();
    assert.notEqual(phone.status().state, "storageFull", "Phone should clear storageFull after recheckStorage");
    assert.deepEqual(phone.status().pausedBookIds, []);

    const macRecovered = await mac.call("sync", {
      snapshot: {
        filePath: book2Path,
        format: "pdf",
        title: "Storage Full Book Mac",
        docId: "doc-full-mac",
        highlights: [],
        notes: [
          {
            id: "n_under_disk_full",
            page: 1,
            quote: "Records keep syncing when storage is full",
            prefix: "",
            suffix: "",
            ai: false,
            scope: "passage",
            body: "Synced despite HTTP 507",
            extras: {},
          },
        ],
        words: [],
        locator: { format: "pdf", page: 1 },
      },
    });
    const macRecoveredStatus = macRecovered.status as { state: string; waitingBookCount: number };
    assert.equal(macRecoveredStatus.waitingBookCount, 0, "Mac waitingBookCount should clear once blob uploads");
    assert.notEqual(macRecoveredStatus.state, "storageFull", "Mac should clear storageFull after upload succeeds");

    // Verify book bytes on disk were never modified (spec §4).
    assert.equal(sha256Hex(fs.readFileSync(book1Path)), book1Sha, "Book 1 bytes must remain untouched");
    assert.equal(sha256Hex(fs.readFileSync(book2Path)), book2Sha, "Book 2 bytes must remain untouched");

    // Verify fake server recorded zero schema validation failures under FAKE_VALIDATE=1.
    const serverState = await adminGet(origin, "/_admin/state");
    assert.equal(serverState.validate, true, "Fake server must have run with FAKE_VALIDATE=1");
    assert.equal(serverState.validationFailures, 0, `Expected 0 FAKE_VALIDATE failures, got ${String(serverState.validationFailures)}`);

    logStep("ALL 7 STEPS PASSED (0 FAKE_VALIDATE schema failures)");
  } finally {
    phone.stop();
    await mac.close();
  }
}

main().catch((error: unknown) => {
  const message = error instanceof Error ? error.stack ?? error.message : String(error);
  process.stderr.write(`[synce2e] FAILED: ${message}\n`);
  process.exit(1);
});
