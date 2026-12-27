import type { HighlightRecord, LookupRecord, NoteRecord, WordRecord } from "../contract/types";
import { clone } from "./canonical";
import type { Clock, TimerHandle } from "./clock";
import { CREDENTIAL_KEY, type CredentialStore } from "./credentials";
import { bookIdForSha, positionId } from "./ids";
import { chooseBlobFile, downloadBookBlob } from "./blobs";
import { parsePairingUrl } from "./pairing";
import { highlightToPayload, lookupToPayload, noteToPayload, placeFromPayload, positionToPayload, wordToPayload, type PlaceRead } from "./payload";
import {
  emptyPersisted,
  type LocalBook,
  type LocalRecord,
  type OutboxBatch,
  type OutboxChange,
  type PersistedSync,
  type StoredPosition,
  type SyncStorage,
} from "./storage";
import {
  deriveSyncStatus,
  ERROR_AFTER_MS,
  POSITION_SETTLE_MS,
  POSITION_TOAST_MS,
  PULL_INTERVAL_MS,
  type SyncStatus,
} from "./status";
import { SyncApiError, SyncNetworkError, UploadBusyError, type SyncTransport } from "./transport";
import type {
  ChangeInput,
  ClientKind,
  DeviceInfo,
  Envelope,
  JsonObject,
  Locator,
  BookListItem,
  OpenConflict,
  PullResponse,
  PushResponse,
  RegisterBookRequest,
} from "./wire";

const BACKOFF_START_MS = 1_000;
const BACKOFF_CAP_MS = 30_000;
const MAX_BATCH_CHANGES = 500;
const MAX_BATCH_BYTES = 7_500_000;
const MAX_PULL_PAGES = 500;
const MAX_FLUSH_ROUNDS = 64;
const utf8Encoder = new TextEncoder();

function recordKey(bookId: string, kind: ClientKind, id: string): string {
  return `${bookId}\0${kind}\0${id}`;
}

function encodedChangeBytes(change: OutboxChange): number {
  return utf8Encoder.encode(JSON.stringify(toChangeInput(change))).byteLength + 1;
}

export interface SyncDevice {
  deviceId: string;
  name: string;
  platform: string;
  appVersion: string;
}

export interface EngineSession {
  /** `http://host:port` from the pairing QR. Never a built-in default. */
  baseUrl: string | null;
  credential: string | null;
}

export interface EngineDeps {
  transport: SyncTransport;
  storage: SyncStorage;
  credentials: CredentialStore;
  clock: Clock;
  device: SyncDevice;
  session: EngineSession;
  pullLimit?: number;
  /** Bytes of a book file kept on this phone (books added here). Null when it is gone. */
  readBookFile?: (book: { sha256: string; format: string }) => Promise<Uint8Array | null>;
}

/** Upload progress of a book added on this phone. */
export type BookUploadState = "queued" | "uploading" | "failed" | "paused";
export interface LocalShelfPatch {
  deleteHighlights?: readonly string[];
  deleteNotes?: readonly string[];
  putHighlights?: readonly HighlightRecord[];
  putNotes?: readonly NoteRecord[];
}

export interface ReadingPlace {
  /** PDF page the reader is already showing. */
  page?: number;
  /** EPUB chapter key, `epubChapterKey(cfi)`. */
  chapterKey?: string;
  /** Markdown section key, `markdownSectionKey(anchor)`. */
  anchor?: string;
  /** The sentence this device remembers, and when it was read (epoch ms). */
  line?: string;
  readAt?: number;
}

/** Where another device left off. */
export interface ReadElsewhere extends Omit<PlaceRead, "read"> {
  /** "your Mac", as it goes after "last read on". */
  device: string;
  /** Epoch ms. */
  at: number;
  locator: Locator;
}

export interface ResumeOffer {
  bookId: string;
  locator: Locator;
  /** The sentence the other device was at. Its locator is often no closer than the chapter. */
  line?: string;
  before?: string;
  deviceId: string;
  deviceName: string;
  seq: number;
  /** Full sentence. Null when the toast stays hidden. */
  toast: string | null;
  toastLead: string | null;
  toastAction: string | null;
  toastDurationMs: number;
}

function newId(): string {
  return globalThis.crypto.randomUUID();
}

function sameKey(change: { bookId: string; kind: string; id: string }, record: { bookId: string; kind: string; id: string }): boolean {
  return change.bookId === record.bookId && change.kind === record.kind && change.id === record.id;
}

/** Spine path before `!`. Two CFIs in one chapter share it. */
export function epubChapterKey(cfi: string): string {
  const inner = cfi.startsWith("epubcfi(") ? cfi.slice("epubcfi(".length).replace(/\)$/, "") : cfi;
  const bang = inner.indexOf("!");
  return bang >= 0 ? inner.slice(0, bang) : inner;
}

/** Section-level key of a Markdown anchor (`mdloc(s=2,a=intro)`). Strips intra-section offsets. */
export function markdownSectionKey(anchor: string): string {
  const match = /^mdloc\(([^)]+)\)/.exec(anchor);
  if (!match) return anchor;
  const fields: Record<string, string> = {};
  for (const part of match[1].split(",")) {
    const eq = part.indexOf("=");
    if (eq > 0) fields[part.slice(0, eq)] = part.slice(eq + 1);
  }
  if (fields.s !== undefined && fields.a !== undefined) {
    return `mdloc(s=${fields.s},a=${fields.a})`;
  }
  return anchor;
}

function readAt(position: StoredPosition): number {
  const place = placeFromPayload(position.payload);
  return place ? Date.parse(place.read) : -Infinity;
}

function isRetryable(error: unknown): boolean {
  if (error instanceof SyncNetworkError) return true;
  if (error instanceof SyncApiError && (error.status === 503 || error.status >= 500)) return true;
  return false;
}

function locatorOf(payload: JsonObject): Locator | null {
  const locator = payload.locator;
  if (!locator || typeof locator !== "object" || Array.isArray(locator)) return null;
  const record = locator as {
    format?: string;
    page?: number;
    cfi?: string;
    anchor?: string;
    progression?: number;
    point?: { x: number; y: number };
  };
  if (record.format === "pdf" && typeof record.page === "number") {
    return { format: "pdf", page: record.page, point: record.point };
  }
  if (record.format === "epub" && typeof record.cfi === "string") {
    return {
      format: "epub",
      cfi: record.cfi,
      progression: typeof record.progression === "number" ? record.progression : undefined,
    };
  }
  if (record.format === "markdown" && typeof record.anchor === "string" && record.anchor.length > 0) {
    return {
      format: "markdown",
      anchor: record.anchor,
      progression: typeof record.progression === "number" ? record.progression : undefined,
    };
  }
  return null;
}

/**
 * One sync engine. Transport, storage, and clock are injected.
 * The phone displays conflicts and does not resolve them.
 */
export class SyncEngine {
  private state: PersistedSync = emptyPersisted();
  private readonly recordIndex = new Map<string, LocalRecord>();
  private flight = 0;
  private active = false;
  private attempts = 0;
  private flushing: Promise<void> | null = null;
  private positionWait: { bookId: string; locator: Locator; place: PlaceRead } | null = null;
  /** Devices already asked about, so one the server no longer lists is not asked for on every pull. */
  private readonly askedDevices = new Set<string>();
  private readonly opened = new Map<string, ResumeOffer>();
  private listed: BookListItem[] = [];
  private readonly listeners = new Set<(status: SyncStatus) => void>();
  private pullTimer: TimerHandle | null = null;
  private backoffTimer: TimerHandle | null = null;
  private errorTimer: TimerHandle | null = null;
  private flushTimer: TimerHandle | null = null;
  private positionTimer: TimerHandle | null = null;
  private readonly pausedBytes = new Map<string, Uint8Array>();
  private uploading: string | null = null;
  private readonly uploadErrors = new Map<string, string>();
  private loaded = false;
  private loadPromise: Promise<void> | null = null;
  private preLoadOps: { bookId: string; book: RegisterBookRequest; patch: LocalShelfPatch }[] = [];
  private persistChain: Promise<void> = Promise.resolve();

  constructor(private readonly deps: EngineDeps) {}

  private get uploads(): string[] {
    if (!Array.isArray(this.state.uploads)) this.state.uploads = [];
    return this.state.uploads;
  }

  /** Origin currently in use. Null until a QR has been redeemed or restored. */
  origin(): string | null {
    return this.deps.session.baseUrl;
  }

  status(): SyncStatus {
    const pendingCount =
      (this.state.inflight?.changes.length ?? 0) +
      (this.state.pending?.changes.length ?? 0) +
      (this.positionWait ? 1 : 0);
    return deriveSyncStatus({
      pendingCount,
      conflictCount: this.state.conflicts.length,
      lastSyncedAt: this.state.lastSyncedAt,
      inFlight: this.flight > 0,
      failureStartedAt: this.state.failureStartedAt,
      storageFull: this.state.storageFull,
      pausedBookIds: this.state.pausedBookIds,
      now: this.deps.clock.now(),
    });
  }

  /** True once a v=2 pairing has been redeemed and credentials restored. */
  isPaired(): boolean {
    return Boolean(this.deps.session.credential && this.deps.session.baseUrl);
  }

  /** Local highlight, note, word, and lookup records for one book. */
  recordsFor(bookId: string): LocalRecord[] {
    return this.state.records.filter((record) => record.bookId === bookId);
  }

  subscribe(listener: (status: SyncStatus) => void): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  /** Open conflicts for the read-only card. There is no resolve method. */
  openConflicts(): OpenConflict[] {
    return clone(this.state.conflicts);
  }

  conflictsFor(bookId: string, kind: ClientKind, id: string): OpenConflict | null {
    return this.state.conflicts.find((conflict) => conflict.bookId === bookId && conflict.kind === kind && conflict.id === id) ?? null;
  }

  /**
   * Resume offer captured by `openBook`. Pull never replaces it.
   * Mid-session position envelopes stay in storage until the next open.
   */
  sessionResume(bookId: string): ResumeOffer | null {
    return this.opened.get(bookId) ?? null;
  }

  async pair(qr: string) {
    const parts = parsePairingUrl(qr);
    this.deps.session.baseUrl = parts.url;
    const redeemed = await this.deps.transport.redeem({
      token: parts.token,
      deviceId: this.deps.device.deviceId,
      name: this.deps.device.name,
      platform: this.deps.device.platform,
      appVersion: this.deps.device.appVersion,
    });
    this.deps.session.credential = redeemed.credential;
    await this.deps.credentials.set(CREDENTIAL_KEY, redeemed.credential);
    this.state.baseUrl = parts.url;
    if (this.state.serverId && this.state.serverId !== redeemed.serverId) {
      this.resetForNewServer(redeemed.serverId);
    } else {
      this.state.serverId = redeemed.serverId;
    }
    this.rememberDevice({
      deviceId: redeemed.deviceId,
      name: this.deps.device.name,
      platform: this.deps.device.platform,
      kind: redeemed.kind,
    });
    this.loaded = true;
    await this.persist();
    this.emit();
    return redeemed;
  }

  async start(): Promise<void> {
    const loadAndReplay = (async () => {
      const loaded = await this.deps.storage.load();
      this.state = loaded ?? emptyPersisted();
      this.rebuildRecordIndex();
      const queued = this.preLoadOps.splice(0);
      for (const op of queued) {
        this.applyLocalShelfSync(op.bookId, op.book, op.patch);
      }
      this.loaded = true;
      if (queued.length > 0) {
        await this.persist();
        this.armFlushSoon();
      }
    })();
    this.loadPromise = loadAndReplay;
    try {
      await loadAndReplay;
    } finally {
      if (this.loadPromise === loadAndReplay) this.loadPromise = null;
    }
    this.deps.session.credential = await this.deps.credentials.get(CREDENTIAL_KEY);
    if (this.state.baseUrl) this.deps.session.baseUrl = this.state.baseUrl;
    this.active = true;
    if (!this.deps.session.credential || !this.deps.session.baseUrl) {
      this.emit();
      return;
    }
    await this.recheckStorage();
    await this.flush();
    await this.pull();
    this.armPull();
  }

  stop(): void {
    this.active = false;
    this.pullTimer?.cancel();
    this.backoffTimer?.cancel();
    this.flushTimer?.cancel();
    this.positionTimer?.cancel();
    this.errorTimer?.cancel();
  }

  async onForeground(): Promise<void> {
    this.active = true;
    await this.recheckStorage();
    await this.flush();
    await this.pull();
    this.armPull();
  }

  async onBackground(): Promise<void> {
    this.active = false;
    this.pullTimer?.cancel();
    await this.flushPositionNow();
  }

  /**
   * Upload a book file. HTTP 507 disk_full or quota_exceeded pauses that book
   * and does not retry. Record push, pull, and register keep running.
   */
  async uploadBook(bookId: string, bytes: Uint8Array, offset = 0): Promise<"uploaded" | "paused"> {
    const book = this.state.books.find((item) => item.bookId === bookId);
    if (!book) throw new SyncApiError(400, "unknown_book", `missing local book ${bookId}`);
    this.pausedBytes.set(bookId, bytes);
    try {
      await this.deps.transport.uploadBlob(book.sha256, bytes, offset);
    } catch (error) {
      if (!isStorageFull(error)) throw error;
      this.state.storageFull = true;
      if (!this.state.pausedBookIds.includes(bookId)) this.state.pausedBookIds.push(bookId);
      await this.persist();
      this.emit();
      return "paused";
    }
    this.clearPaused(bookId);
    await this.persist();
    this.emit();
    return "uploaded";
  }

  /** Try paused uploads again. A successful upload clears storageFull. */
  async recheckStorage(): Promise<void> {
    if (!this.state.storageFull && this.state.pausedBookIds.length === 0) return;
    let serverBooks: BookListItem[] | null = null;
    for (const bookId of [...this.state.pausedBookIds]) {
      const bytes = this.pausedBytes.get(bookId);
      const book = this.state.books.find((item) => item.bookId === bookId);
      if (!book) continue;
      if (!bytes) {
        // After an app restart pausedBytes is empty; check whether the server already has the blob.
        try {
          if (serverBooks === null) {
            serverBooks = (await this.deps.transport.books()).books;
          }
          const remote = serverBooks.find((item) => item.bookId === bookId);
          let alreadyStored =
            remote !== undefined &&
            ((remote.sha256 === book.sha256 && remote.hasBlob) ||
              remote.files.some((file) => file.sha256 === book.sha256 && file.hasBlob));
          if (!alreadyStored) {
            try {
              await this.deps.transport.blob(book.sha256, book.size > 0 ? { start: 0, end: 0 } : undefined);
              alreadyStored = true;
            } catch (blobError) {
              if (blobError instanceof SyncApiError && blobError.status === 404) {
                alreadyStored = false;
              } else {
                throw blobError;
              }
            }
          }
          if (alreadyStored) {
            this.clearPaused(bookId);
          }
        } catch (error) {
          if (isRetryable(error) || error instanceof UploadBusyError) continue;
          throw error;
        }
        continue;
      }
      try {
        await this.deps.transport.uploadBlob(book.sha256, bytes);
        this.clearPaused(bookId);
      } catch (error) {
        if (isStorageFull(error)) {
          this.state.storageFull = true;
          continue;
        }
        if (isRetryable(error) || error instanceof UploadBusyError) continue;
        throw error;
      }
    }
    if (this.state.pausedBookIds.length === 0) this.state.storageFull = false;
    await this.persist();
    this.emit();
  }

  /** Error-chip action. Sends the same outbox ids immediately. */
  async retryNow(): Promise<void> {
    this.backoffTimer?.cancel();
    this.attempts = 0;
    await this.flush();
  }

  private upsertBookInMemory(input: RegisterBookRequest, preferredBookId?: string): string {
    // HTML is device-only. Distinguish the same bytes imported as a synced Markdown file.
    const provisional = input.format === "html" ? localHtmlId(input.sha256) : bookIdForSha(input.sha256);
    let book = this.state.books.find(
      (item) =>
        (preferredBookId !== undefined && item.bookId === preferredBookId) ||
        item.bookId === provisional ||
        (input.docId !== undefined && item.docId === input.docId),
    );
    if (!book) {
      book = {
        bookId: preferredBookId ?? provisional,
        sha256: input.sha256,
        size: input.size,
        format: input.format,
        docId: input.docId,
        title: input.title,
        filename: input.filename,
        registeredForServerId: null,
      };
      this.state.books.push(book);
    } else {
      // A new file for a known docId (an edited copy) must be registered so the server attaches it (spec §3.3).
      if (book.sha256 !== input.sha256) book.registeredForServerId = null;
      book.sha256 = input.sha256;
      book.size = input.size;
      book.format = input.format;
      book.docId = input.docId;
      book.title = input.title;
      book.filename = input.filename;
    }
    return book.bookId;
  }

  /**
   * A file added on this phone. The same SHA-256 already in the library is that
   * book (nothing queued). Otherwise the book is tracked and queued for
   * register + blob upload; the queue is persisted and keyed by book, so a
   * restart or a retry never makes a second book.
   */
  async importBook(input: RegisterBookRequest): Promise<{ bookId: string; existing: boolean }> {
    if (input.format === "html") {
      const bookId = localHtmlId(input.sha256);
      if (this.state.books.some((item) => item.bookId === bookId)) return { bookId, existing: true };
      await this.trackBook(input);
      this.emit();
      return { bookId, existing: false };
    }
    const known = this.bookIdForSha(input.sha256);
    if (known) return { bookId: known, existing: true };
    const bookId = await this.trackBook(input);
    if (!this.uploads.includes(bookId)) this.uploads.push(bookId);
    this.uploadErrors.delete(bookId);
    await this.persist();
    this.emit();
    this.armFlushSoon();
    return { bookId, existing: false };
  }

  /** Null once the book is on the server (or was never added here). */
  uploadState(bookId: string): BookUploadState | null {
    if (!this.uploads.includes(bookId)) return null;
    if (this.uploading === bookId) return "uploading";
    if (this.state.pausedBookIds.includes(bookId)) return "paused";
    if (this.uploadErrors.has(bookId)) return "failed";
    return "queued";
  }

  private bookIdForSha(sha256: string): string | null {
    const local = this.state.books.find((book) => !isLocalHtml(book.bookId) && book.sha256 === sha256);
    if (local) return local.bookId;
    const listed = this.listed.find((item) => item.sha256 === sha256 || item.files.some((file) => file.sha256 === sha256));
    return listed?.bookId ?? null;
  }

  async trackBook(input: RegisterBookRequest): Promise<string> {
    const bookId = this.upsertBookInMemory(input);
    await this.persist();
    return bookId;
  }

  /**
   * Synchronously tracks the book and stages all local shelf mutations into the outbox
   * in user order (deleteHighlights -> deleteNotes -> putHighlights -> putNotes), then
   * persists once on the serialized persist lane. Ops arriving before start() finishes
   * loading are queued in FIFO order and replayed onto the loaded state before saving.
   */
  applyLocalShelf(bookId: string, book: RegisterBookRequest, patch: LocalShelfPatch): Promise<void> {
    const clonedPatch: LocalShelfPatch = {
      deleteHighlights: patch.deleteHighlights ? [...patch.deleteHighlights] : undefined,
      deleteNotes: patch.deleteNotes ? [...patch.deleteNotes] : undefined,
      putHighlights: patch.putHighlights ? clone([...patch.putHighlights]) : undefined,
      putNotes: patch.putNotes ? clone([...patch.putNotes]) : undefined,
    };
    if (!this.loaded) {
      this.preLoadOps.push({ bookId, book: clone(book), patch: clonedPatch });
      this.applyLocalShelfSync(bookId, book, clonedPatch);
      this.emit();
      return this.loadPromise ?? Promise.resolve();
    }
    this.applyLocalShelfSync(bookId, book, clonedPatch);
    return this.persist().then(() => {
      this.armFlushSoon();
      this.emit();
    });
  }

  private applyLocalShelfSync(bookId: string, book: RegisterBookRequest, patch: LocalShelfPatch): void {
    const targetBookId = this.upsertBookInMemory(book, bookId);
    for (const highlightId of patch.deleteHighlights ?? []) {
      const highlight = this.findRecord(targetBookId, "highlight", highlightId);
      const note = this.findRecord(targetBookId, "note", highlightId);
      if (note) this.stage(targetBookId, "note", highlightId, note.payload, true);
      this.stage(targetBookId, "highlight", highlightId, highlight?.payload ?? { extras: {} }, true);
    }
    for (const noteId of patch.deleteNotes ?? []) {
      const current = this.findRecord(targetBookId, "note", noteId);
      this.stage(targetBookId, "note", noteId, current?.payload ?? { extras: {} }, true);
    }
    for (const highlight of patch.putHighlights ?? []) {
      this.stage(targetBookId, "highlight", highlight.id, highlightToPayload(highlight), false);
    }
    for (const note of patch.putNotes ?? []) {
      this.stage(targetBookId, "note", note.id, noteToPayload(note), false);
    }
  }

  async putHighlight(bookId: string, highlight: HighlightRecord): Promise<void> {
    await this.put(bookId, "highlight", highlight.id, highlightToPayload(highlight), false);
  }

  async putNote(bookId: string, note: NoteRecord): Promise<void> {
    await this.put(bookId, "note", note.id, noteToPayload(note), false);
  }

  async putWord(bookId: string, word: WordRecord): Promise<void> {
    await this.put(bookId, "word", word.id, wordToPayload(word), false);
  }

  async putLookup(bookId: string, wordId: string, lookup: LookupRecord): Promise<void> {
    await this.put(bookId, "lookup", lookup.id, lookupToPayload(wordId, lookup), false);
  }

  async deleteRecord(bookId: string, kind: ClientKind, id: string): Promise<void> {
    const current = this.findRecord(bookId, kind, id);
    const payload = current?.payload ?? { extras: {} };
    await this.put(bookId, kind, id, payload, true);
  }

  /**
   * Highlight plus its note, one pending batch. The note's id is the
   * highlight's id. Kind keeps the two records apart.
   */
  async deleteHighlight(bookId: string, highlightId: string): Promise<void> {
    const highlight = this.findRecord(bookId, "highlight", highlightId);
    const note = this.findRecord(bookId, "note", highlightId);
    if (note) this.stage(bookId, "note", highlightId, note.payload, true);
    this.stage(bookId, "highlight", highlightId, highlight?.payload ?? { extras: {} }, true);
    await this.persist();
    this.armFlushSoon();
    this.emit();
  }

  /** Push after the page has settled for 2s. Background flushes immediately. */
  updatePosition(bookId: string, locator: Locator, place?: Omit<PlaceRead, "read">): void {
    if (isLocalHtml(bookId)) return;
    this.positionWait = { bookId, locator, place: { ...place, read: this.deps.clock.iso() } };
    this.positionTimer?.cancel();
    this.positionTimer = this.deps.clock.setTimeout(() => {
      this.positionTimer = null;
      return this.flushPositionNow();
    }, POSITION_SETTLE_MS);
    this.emit();
  }

  async openBook(bookId: string, here?: ReadingPlace): Promise<ResumeOffer | null> {
    const best = this.latestPosition(bookId);
    const place = best && placeFromPayload(best.payload);
    // The reader may have gone on here since, without a connection to say so.
    if (!best || (place && here?.readAt !== undefined && Date.parse(place.read) < here.readAt)) {
      this.opened.delete(bookId);
      return null;
    }
    const deviceId = typeof best.payload.deviceId === "string" ? best.payload.deviceId : best.deviceId;
    const deviceName = await this.deviceName(deviceId);
    const locator = locatorOf(best.payload);
    if (!locator) return null;
    const offer = this.resumeOffer(bookId, locator, deviceId, deviceName, best.seq, place, here);
    this.opened.set(bookId, offer);
    return offer;
  }


  /** Server book list, plus books added here that the list does not show yet. */
  listedBooks(): BookListItem[] {
    if (this.listed.length === 0) return this.state.books.map((book) => localBookToListItem(book));
    const listed = clone(this.listed);
    for (const book of this.state.books) {
      if (isLocalHtml(book.bookId)) listed.push(localBookToListItem(book));
    }
    for (const bookId of this.uploads) {
      const book = this.state.books.find((item) => item.bookId === bookId);
      if (book && !listed.some((item) => item.bookId === bookId || (!isLocalHtml(item.bookId) && item.sha256 === book.sha256))) {
        listed.push(localBookToListItem(book));
      }
    }
    return listed;
  }

  latestPosition(bookId: string): StoredPosition | null {
    const all = this.state.positions.filter((position) => position.bookId === bookId && !position.deleted);
    let best: StoredPosition | null = null;
    for (const position of all) if (!best || position.seq > best.seq) best = position;
    // A device that was offline sends its place late, so the time it was read decides once it is known.
    if (best && readAt(best) > -Infinity) for (const position of all) if (readAt(position) > readAt(best)) best = position;
    return best;
  }

  /** The last place another device was at in this book, if it said when. */
  readElsewhere(bookId: string): ReadElsewhere | null {
    let best: StoredPosition | null = null;
    for (const position of this.state.positions) {
      if (position.bookId !== bookId || position.deleted || position.deviceId === this.deps.device.deviceId) continue;
      if (readAt(position) > (best ? readAt(best) : -Infinity)) best = position;
    }
    const place = best && placeFromPayload(best.payload);
    const locator = best && locatorOf(best.payload);
    if (!best || !place || !locator) return null;
    const { read, ...rest } = place;
    return { ...rest, device: this.knownDevice(best.deviceId) ?? "another device", at: Date.parse(read), locator };
  }

  async refreshLibrary(): Promise<BookListItem[]> {
    if (!this.isPaired()) return this.listedBooks();
    const response = await this.deps.transport.books();
    this.listed = response.books;
    for (const item of response.books) this.upsertListedBook(item);
    await this.persist();
    this.emit();
    return this.listedBooks();
  }

  async downloadBookBytes(bookId: string): Promise<{ sha256: string; bytes: Uint8Array; format: string; size: number }> {
    if (this.listed.length === 0 && this.isPaired()) {
      try {
        await this.refreshLibrary();
      } catch {
        // Fall through and try the cached list / local book.
      }
    }
    const listed = this.listed.find((item) => item.bookId === bookId);
    const local = this.state.books.find((item) => item.bookId === bookId);
    const book = listed ?? (local ? localBookToListItem(local) : null);
    if (!book) throw new SyncApiError(404, "not_found", `no book ${bookId}`);
    const bytes = await downloadBookBlob(this.deps.transport, book);
    const chosen = chooseBlobFile(book);
    return {
      sha256: chosen?.sha256 ?? book.sha256,
      bytes,
      format: book.format,
      size: bytes.byteLength,
    };
  }

  /**
   * Drop credentials and remote sync state. Local highlight shelves in
   * AsyncStorage are left alone. The engine stays started so a new pair works.
   */
  async unpair(): Promise<void> {
    this.pullTimer?.cancel();
    this.backoffTimer?.cancel();
    this.flushTimer?.cancel();
    this.positionTimer?.cancel();
    this.errorTimer?.cancel();
    this.pullTimer = null;
    this.backoffTimer = null;
    this.flushTimer = null;
    this.positionTimer = null;
    this.errorTimer = null;
    this.positionWait = null;
    this.flushing = null;
    this.listed = [];
    this.opened.clear();
    this.pausedBytes.clear();
    this.attempts = 0;
    this.flight = 0;
    this.deps.session.baseUrl = null;
    this.deps.session.credential = null;
    await this.deps.credentials.delete(CREDENTIAL_KEY);
    const localBooks = this.state.books.filter((book) => isLocalHtml(book.bookId));
    this.state = { ...emptyPersisted(), books: localBooks };
    this.recordIndex.clear();
    this.preLoadOps = [];
    this.loaded = true;
    await this.persist();
    this.emit();
  }

  exportState(): PersistedSync {
    return clone(this.state);
  }

  /** Idempotent page apply. Saving the cursor is the caller's `pull`. */
  applyPulledPage(page: PullResponse): void {
    if (this.state.serverId && page.serverId !== this.state.serverId) {
      this.resetForNewServer(page.serverId);
      return;
    }
    if (!this.state.serverId) this.state.serverId = page.serverId;
    for (const envelope of page.changes) this.applyEnvelope(envelope);
    this.state.cursor = page.cursor;
    this.state.lastSyncedAt = this.deps.clock.iso();
  }

  async pull(): Promise<void> {
    if (!this.deps.session.credential || !this.deps.session.baseUrl) return;
    let inFlight = true;
    this.flight += 1;
    this.emit();
    try {
      let since = this.state.cursor;
      const limit = this.deps.pullLimit ?? 1000;
      for (let pageCount = 0; pageCount < MAX_PULL_PAGES; pageCount += 1) {
        const page = await this.deps.transport.pull(since, limit);
        if (this.state.serverId && page.serverId !== this.state.serverId) {
          this.resetForNewServer(page.serverId);
          await this.persist();
          inFlight = false;
          if (this.flight > 0) this.flight -= 1;
          if (!this.flushing) await this.flush();
          return;
        }
        this.applyPulledPage(page);
        const progressed = this.state.cursor > since || page.changes.length > 0;
        since = this.state.cursor;
        await this.persist();
        if (!page.hasMore || !progressed) break;
      }
      this.clearFailure();
      // clearFailure cancels the backoff retry; queued uploads go out now that the server answers.
      if (this.uploads.some((bookId) => !this.uploadErrors.has(bookId))) this.armFlushSoon();
      await this.refreshLibraryQuiet();
      await this.meetDevices();
    } catch (error) {
      this.noteFailure(error);
    } finally {
      if (inFlight && this.flight > 0) this.flight -= 1;
      this.emit();
    }
  }

  async flush(): Promise<void> {
    if (this.flushing) {
      await this.flushing;
      if ((this.state.pending?.changes.length ?? 0) > 0 && !this.state.inflight) return this.flush();
      return;
    }
    this.flushing = this.flushUploads().then(() => this.flushOnce()).finally(() => {
      this.flushing = null;
    });
    await this.flushing;
  }

  private promotePendingBatch(): void {
    if (this.state.inflight || !this.state.pending || this.state.pending.changes.length === 0) return;
    const all = this.state.pending.changes;
    const taken: OutboxChange[] = [];
    let bytes = 128;
    for (const change of all) {
      const size = encodedChangeBytes(change);
      if (taken.length > 0 && (taken.length >= MAX_BATCH_CHANGES || bytes + size > MAX_BATCH_BYTES)) break;
      taken.push(change);
      bytes += size;
    }
    if (taken.length === all.length) {
      this.state.inflight = this.state.pending;
      this.state.pending = null;
    } else {
      this.state.inflight = { batchId: this.state.pending.batchId, changes: taken };
      this.state.pending = { batchId: newId(), changes: all.slice(taken.length) };
    }
  }

  private async flushOnce(depth = 0): Promise<void> {
    if (!this.state.inflight && this.state.pending && this.state.pending.changes.length > 0) {
      this.promotePendingBatch();
      await this.persist();
    }
    const batch = this.state.inflight;
    if (!batch || batch.changes.length === 0) return;
    if (!this.deps.session.credential || !this.deps.session.baseUrl) return;
    // Records for a book still uploading from this phone wait, so the book is never registered before its file.
    if (batch.changes.some((change) => this.uploads.includes(change.bookId) && !this.uploadErrors.has(change.bookId))) return;
    let inFlight = false;
    try {
      await this.registerBooks(batch);
      inFlight = true;
      this.flight += 1;
      this.emit();
      const response = await this.deps.transport.push({
        batchId: batch.batchId,
        changes: batch.changes.map(toChangeInput),
      });
      inFlight = false;
      if (this.flight > 0) this.flight -= 1;
      this.applyPush(batch, response);
      this.state.inflight = null;
      this.attempts = 0;
      this.clearFailure();
      await this.persist();
      this.emit();
      await this.pull();
      if (depth + 1 < MAX_FLUSH_ROUNDS && (this.state.pending?.changes.length ?? 0) > 0) {
        await this.flushOnce(depth + 1);
      }
    } catch (error) {
      if (inFlight && this.flight > 0) this.flight -= 1;
      if (error instanceof SyncApiError && error.code === "use_register" && error.status === 400) {
        if (this.state.inflight) {
          if (!this.state.pending) {
            this.state.pending = this.state.inflight;
          } else {
            const merged: OutboxBatch = {
              batchId: this.state.pending.batchId,
              changes: [...this.state.inflight.changes],
            };
            for (const change of this.state.pending.changes) this.coalesce(merged, change);
            this.state.pending = merged;
          }
          this.state.inflight = null;
        }
        await this.persist();
        this.emit();
        return;
      }
      if (error instanceof SyncApiError && error.code === "change_id_reused" && error.status === 422 && this.state.inflight) {
        this.state.inflight = {
          batchId: newId(),
          changes: this.state.inflight.changes.map((change) => ({ ...change, changeId: newId() })),
        };
        await this.persist();
        this.emit();
        return;
      }
      this.noteFailure(error);
      if (isRetryable(error)) this.scheduleBackoff();
      await this.persist();
      this.emit();
    }
  }

  private applyPush(batch: OutboxBatch, response: PushResponse): void {
    const retry: OutboxChange[] = [];
    const changeById = new Map(batch.changes.map((item) => [item.changeId, item]));
    for (const result of response.results) {
      const change = changeById.get(result.changeId);
      if (!change) continue;
      const record = this.findRecord(change.bookId, change.kind, change.id);
      switch (result.status) {
        case "applied":
        case "noop":
          if (record && result.version !== undefined) {
            record.serverVersion = result.version;
            if (record.generation === change.generation) record.dirty = false;
            else this.retargetPending(record);
          }
          if (change.kind === "position" && record && result.seq !== undefined) {
            this.upsertPosition({
              bookId: record.bookId,
              id: record.id,
              deviceId: this.deps.device.deviceId,
              seq: result.seq,
              version: result.version ?? record.serverVersion,
              deleted: record.deleted,
              payload: clone(record.payload),
            });
          }
          break;
        case "conflict":
          if (record) record.heldGeneration = record.generation;
          break;
        case "rejected":
          if (result.error?.code === "unknown_book") {
            const book = this.state.books.find((item) => item.bookId === change.bookId);
            if (book) book.registeredForServerId = null;
            retry.push({ ...change, changeId: newId() });
          } else if (result.error?.code === "change_id_reused") {
            retry.push({ ...change, changeId: newId() });
          } else if (record) {
            record.heldGeneration = record.generation;
          }
          break;
      }
    }
    if (retry.length > 0) {
      if (!this.state.pending) this.state.pending = { batchId: newId(), changes: [] };
      for (const change of retry) this.coalesce(this.state.pending, change);
    }
  }

  /**
   * Upload the blob first (HEAD, then resume from Upload-Offset), then register, so the Mac never
   * lists a phone-added book without its file. One book at a time; the queue is persisted.
   */
  private async flushUploads(): Promise<void> {
    if (this.uploads.length === 0 || !this.isPaired()) return;
    let uploaded = false;
    for (const queuedId of [...this.uploads]) {
      const book = this.state.books.find((item) => item.bookId === queuedId);
      if (!book) {
        this.state.uploads = this.uploads.filter((id) => id !== queuedId);
        continue;
      }
      if (this.state.pausedBookIds.includes(book.bookId)) continue;
      this.uploading = book.bookId;
      this.emit();
      try {
        const head = await this.deps.transport.headBlob(book.sha256);
        if (!head.complete) {
          const bytes = (await this.deps.readBookFile?.(book)) ?? null;
          if (!bytes) throw new SyncApiError(404, "not_found", "The book file is no longer on this phone.");
          if ((await this.uploadBook(book.bookId, bytes, head.offset)) === "paused") continue;
        }
        await this.registerBook(book);
        this.state.uploads = this.uploads.filter((id) => id !== book.bookId);
        this.uploadErrors.delete(book.bookId);
        uploaded = true;
        if (!this.state.inflight && (this.state.pending?.changes.length ?? 0) === 0) this.clearFailure();
        await this.persist();
      } catch (error) {
        // Another upload holds the server's lock: stay queued without an error; the next sync retries.
        if (error instanceof UploadBusyError) continue;
        this.noteFailure(error);
        if (isRetryable(error)) {
          // Offline or the server is down: stays queued and retries with backoff.
          this.scheduleBackoff();
          break;
        }
        this.uploadErrors.set(book.bookId, error instanceof Error ? error.message : String(error));
      } finally {
        this.uploading = null;
        this.emit();
      }
    }
    // The book leaves the upload queue, so the library needs the server's record for it.
    if (uploaded) await this.refreshLibraryQuiet();
  }

  private async registerBooks(batch: OutboxBatch): Promise<void> {
    const bookIds = [...new Set(batch.changes.map((change) => change.bookId))];
    for (const bookId of bookIds) {
      const book = this.state.books.find((item) => item.bookId === bookId);
      if (!book) throw new SyncApiError(400, "unknown_book", `missing local book ${bookId}`);
      await this.registerBook(book);
    }
  }

  private async registerBook(book: LocalBook): Promise<void> {
    if (book.registeredForServerId === this.state.serverId) return;
    const response = await this.deps.transport.registerBook({
      sha256: book.sha256,
      size: book.size,
      format: book.format,
      docId: book.docId,
      title: book.title,
      filename: book.filename,
    });
    if (response.bookId !== book.bookId) this.adoptBookId(book.bookId, response.bookId);
    const current = this.state.books.find((item) => item.bookId === response.bookId);
    if (current) current.registeredForServerId = this.state.serverId;
    await this.persist();
  }

  private adoptBookId(from: string, to: string): void {
    const book = this.state.books.find((item) => item.bookId === from);
    if (book) book.bookId = to;
    this.state.uploads = [...new Set(this.uploads.map((id) => (id === from ? to : id)))];
    for (const record of this.state.records) if (record.bookId === from) record.bookId = to;
    this.rebuildRecordIndex();
    for (const position of this.state.positions) if (position.bookId === from) position.bookId = to;
    for (const batch of [this.state.inflight, this.state.pending]) {
      if (!batch) continue;
      for (const change of batch.changes) if (change.bookId === from) change.bookId = to;
    }
  }

  private async put(bookId: string, kind: ClientKind, id: string, payload: JsonObject, deleted: boolean): Promise<void> {
    this.stage(bookId, kind, id, payload, deleted);
    await this.persist();
    this.armFlushSoon();
    this.emit();
  }

  private stage(bookId: string, kind: ClientKind, id: string, payload: JsonObject, deleted: boolean): void {
    // Device-only edits persist in the normal shelf and progress stores.
    if (isLocalHtml(bookId)) return;
    let record = this.findRecord(bookId, kind, id);
    if (!record) {
      record = {
        bookId,
        kind,
        id,
        serverVersion: 0,
        deleted,
        payload: clone(payload),
        dirty: true,
        generation: 1,
        heldGeneration: null,
      };
      this.state.records.push(record);
      this.recordIndex.set(recordKey(bookId, kind, id), record);
    } else {
      record.payload = clone(payload);
      record.deleted = deleted;
      record.generation += 1;
      record.dirty = true;
      record.heldGeneration = null;
    }
    this.enqueue(record);
  }

  private enqueue(record: LocalRecord): void {
    if (record.heldGeneration !== null && record.heldGeneration === record.generation) return;
    if (!this.state.pending) this.state.pending = { batchId: newId(), changes: [] };
    const existing = this.state.pending.changes.find((change) => sameKey(change, record));
    if (existing) {
      existing.deleted = record.deleted;
      existing.payload = clone(record.payload);
      existing.clientTime = this.deps.clock.iso();
      existing.generation = record.generation;
      existing.baseVersion = record.serverVersion;
      return;
    }
    // A change already on the wire keeps its body. This one waits in the next batch.
    this.state.pending.changes.push(this.changeFrom(record));
  }

  private changeFrom(record: LocalRecord): OutboxChange {
    return {
      changeId: newId(),
      bookId: record.bookId,
      kind: record.kind,
      id: record.id,
      baseVersion: record.serverVersion,
      deleted: record.deleted,
      clientTime: this.deps.clock.iso(),
      payload: clone(record.payload),
      generation: record.generation,
    };
  }

  private coalesce(batch: OutboxBatch, change: OutboxChange): void {
    const existing = batch.changes.find((item) => sameKey(item, change));
    if (existing) {
      existing.deleted = change.deleted;
      existing.payload = clone(change.payload);
      existing.clientTime = change.clientTime;
      existing.generation = change.generation;
      existing.baseVersion = change.baseVersion;
      return;
    }
    batch.changes.push(change);
  }

  private retargetPending(record: LocalRecord): void {
    const pending = this.state.pending?.changes.find((change) => sameKey(change, record));
    if (pending) pending.baseVersion = record.serverVersion;
  }

  private applyEnvelope(envelope: Envelope): void {
    if (envelope.kind === "book") {
      this.applyBookEnvelope(envelope);
      return;
    }
    if (envelope.conflict) this.upsertConflict(envelope.conflict);
    else this.state.conflicts = this.state.conflicts.filter((conflict) => !sameKey(conflict, envelope));

    if (envelope.kind === "position") {
      const deviceId = typeof envelope.payload.deviceId === "string" ? envelope.payload.deviceId : envelope.deviceId;
      this.upsertPosition({
        bookId: envelope.bookId,
        id: envelope.id,
        deviceId,
        seq: envelope.seq,
        version: envelope.version,
        deleted: envelope.deleted,
        payload: clone(envelope.payload),
      });
    }

    const kind = envelope.kind;
    const local = this.findRecord(envelope.bookId, kind, envelope.id);
    if (local?.dirty) return;
    if (!local) {
      const inserted: LocalRecord = {
        bookId: envelope.bookId,
        kind,
        id: envelope.id,
        serverVersion: envelope.version,
        deleted: envelope.deleted,
        payload: clone(envelope.payload),
        dirty: false,
        generation: 0,
        heldGeneration: null,
      };
      this.state.records.push(inserted);
      this.recordIndex.set(recordKey(envelope.bookId, kind, envelope.id), inserted);
      return;
    }
    local.serverVersion = envelope.version;
    local.deleted = envelope.deleted;
    local.payload = clone(envelope.payload);
    local.dirty = false;
    local.heldGeneration = null;
  }

  private applyBookEnvelope(envelope: Envelope): void {
    const payload = envelope.payload;
    const sha = typeof payload.currentSha256 === "string" ? payload.currentSha256 : "";
    let book = this.state.books.find((item) => item.bookId === envelope.bookId);
    if (!book) {
      book = {
        bookId: envelope.bookId,
        sha256: sha,
        size: 0,
        format: typeof payload.format === "string" ? payload.format : "",
        docId: typeof payload.docId === "string" ? payload.docId : undefined,
        title: typeof payload.title === "string" ? payload.title : "",
        filename: typeof payload.filename === "string" ? payload.filename : "",
        registeredForServerId: this.state.serverId,
      };
      this.state.books.push(book);
      return;
    }
    if (sha) book.sha256 = sha;
    if (typeof payload.title === "string") book.title = payload.title;
    if (typeof payload.filename === "string") book.filename = payload.filename;
    if (typeof payload.format === "string") book.format = payload.format;
  }

  private upsertConflict(conflict: OpenConflict): void {
    this.state.conflicts = this.state.conflicts.filter((item) => item.conflictId !== conflict.conflictId && !sameKey(item, conflict));
    this.state.conflicts.push(clone(conflict));
  }

  private upsertPosition(position: StoredPosition): void {
    const index = this.state.positions.findIndex((item) => item.bookId === position.bookId && item.id === position.id);
    if (index < 0) {
      this.state.positions.push(position);
      return;
    }
    if (this.state.positions[index].seq > position.seq) return;
    this.state.positions[index] = position;
  }

  private resetForNewServer(serverId: string): void {
    this.state.serverId = serverId;
    this.state.cursor = 0;
    this.state.conflicts = [];
    this.state.devices = [];
    this.state.positions = [];
    this.state.inflight = null;
    this.state.pending = null;
    this.state.lastSyncedAt = null;
    this.clearFailure();
    for (const book of this.state.books) book.registeredForServerId = null;
    for (const record of this.state.records) {
      record.serverVersion = 0;
      record.dirty = true;
      record.heldGeneration = null;
      record.generation += 1;
      this.enqueue(record);
    }
  }

  private async flushPositionNow(): Promise<void> {
    const waiting = this.positionWait;
    this.positionWait = null;
    this.positionTimer?.cancel();
    this.positionTimer = null;
    if (!waiting) return;
    const id = positionId(waiting.bookId, this.deps.device.deviceId);
    const payload = positionToPayload(waiting.bookId, this.deps.device.deviceId, waiting.locator, waiting.place);
    await this.put(waiting.bookId, "position", id, payload as unknown as JsonObject, false);
    await this.flush();
  }

  private resumeOffer(
    bookId: string,
    locator: Locator,
    deviceId: string,
    deviceName: string,
    seq: number,
    place: PlaceRead | null,
    here?: ReadingPlace,
  ): ResumeOffer {
    const own = deviceId === this.deps.device.deviceId;
    // A chapter is long, so two places in it are the same only when they are at the same line.
    const sameLine = !place?.line || place.line === here?.line;
    let near = false;
    let action = "Back";
    if (locator.format === "pdf") {
      action = `Back to p. ${locator.page}`;
      if (here?.page !== undefined && Math.abs(here.page - locator.page) <= 1) near = true;
    } else if (locator.format === "epub") {
      const chapter = epubChapterKey(locator.cfi);
      action = `Back to ${chapter}`;
      if (here?.chapterKey !== undefined && here.chapterKey === chapter) near = sameLine;
    } else {
      const section = markdownSectionKey(locator.anchor);
      action = "Back";
      if (here?.anchor !== undefined && markdownSectionKey(here.anchor) === section) near = sameLine;
    }
    const lead = `Opened where you left off on ${deviceName}`;
    const show = !own && !near;
    return {
      bookId,
      locator,
      line: own ? undefined : place?.line,
      before: own ? undefined : place?.before,
      deviceId,
      deviceName,
      seq,
      toast: show ? `${lead} · ${action}` : null,
      toastLead: show ? lead : null,
      toastAction: show ? action : null,
      toastDurationMs: POSITION_TOAST_MS,
    };
  }

  /** What to call a device that is not this one. Every phone and tablet has the same name. */
  private knownDevice(deviceId: string): string | undefined {
    const device = this.state.devices.find((item) => item.deviceId === deviceId);
    return device && (device.kind === "mac" ? "your Mac" : "your other device");
  }

  private async deviceName(deviceId: string): Promise<string> {
    const known = this.knownDevice(deviceId);
    if (known) return known;
    if (!this.isPaired()) return "another device";
    try {
      const list = await this.deps.transport.devices();
      this.state.devices = list.devices;
      await this.persist();
      return this.knownDevice(deviceId) ?? "another device";
    } catch {
      return "another device";
    }
  }

  /** Learns the kind of a device whose place has just arrived, so the library can say "your Mac". */
  private async meetDevices(): Promise<void> {
    const strangers = this.state.positions.map((position) => position.deviceId).filter((id) =>
      id !== this.deps.device.deviceId && !this.askedDevices.has(id) && !this.state.devices.some((device) => device.deviceId === id));
    if (strangers.length === 0) return;
    try {
      const { devices } = await this.deps.transport.devices();
      for (const id of strangers) this.askedDevices.add(id);
      this.state.devices = devices;
      await this.persist();
    } catch {
      // Asked again after the next pull.
    }
  }

  private rememberDevice(device: DeviceInfo): void {
    this.state.devices = this.state.devices.filter((item) => item.deviceId !== device.deviceId);
    this.state.devices.push(device);
  }

  private clearPaused(bookId: string): void {
    this.pausedBytes.delete(bookId);
    this.state.pausedBookIds = this.state.pausedBookIds.filter((id) => id !== bookId);
    if (this.state.pausedBookIds.length === 0) this.state.storageFull = false;
  }


  private async refreshLibraryQuiet(): Promise<void> {
    try {
      await this.refreshLibrary();
    } catch {
      // A book-list failure must not fail an otherwise successful pull.
    }
  }

  private upsertListedBook(item: BookListItem): void {
    let book = this.state.books.find((entry) => entry.bookId === item.bookId);
    if (!book) {
      book = {
        bookId: item.bookId,
        sha256: item.sha256,
        size: item.size,
        format: item.format,
        docId: item.docId,
        title: item.title,
        filename: item.filename,
        registeredForServerId: this.state.serverId,
      };
      this.state.books.push(book);
      return;
    }
    if (item.sha256) book.sha256 = item.sha256;
    if (item.size) book.size = item.size;
    if (item.format) book.format = item.format;
    if (item.docId !== undefined) book.docId = item.docId;
    if (item.title) book.title = item.title;
    if (item.filename) book.filename = item.filename;
    book.registeredForServerId = this.state.serverId;
  }

  private rebuildRecordIndex(): void {
    this.recordIndex.clear();
    for (const record of this.state.records) {
      this.recordIndex.set(recordKey(record.bookId, record.kind, record.id), record);
    }
  }

  private findRecord(bookId: string, kind: ClientKind, id: string): LocalRecord | undefined {
    return this.recordIndex.get(recordKey(bookId, kind, id));
  }

  private noteFailure(error: unknown): void {
    if (!isRetryable(error)) {
      this.emit();
      return;
    }
    if (this.state.failureStartedAt === null) {
      this.state.failureStartedAt = this.deps.clock.now();
      this.armErrorThreshold();
    }
  }

  private clearFailure(): void {
    this.state.failureStartedAt = null;
    this.attempts = 0;
    this.backoffTimer?.cancel();
    this.errorTimer?.cancel();
    this.errorTimer = null;
  }

  private armErrorThreshold(): void {
    this.errorTimer?.cancel();
    if (this.state.failureStartedAt === null) return;
    const due = this.state.failureStartedAt + ERROR_AFTER_MS - this.deps.clock.now();
    this.errorTimer = this.deps.clock.setTimeout(() => this.emit(), Math.max(0, due));
  }

  private scheduleBackoff(): void {
    this.backoffTimer?.cancel();
    const delay = Math.min(BACKOFF_CAP_MS, BACKOFF_START_MS * 2 ** this.attempts);
    this.attempts += 1;
    this.backoffTimer = this.deps.clock.setTimeout(() => this.flush(), delay);
  }

  private armPull(): void {
    this.pullTimer?.cancel();
    if (!this.active) return;
    this.pullTimer = this.deps.clock.setTimeout(() => this.pull().finally(() => this.armPull()), PULL_INTERVAL_MS);
  }

  private armFlushSoon(): void {
    if (this.flushTimer) return;
    this.flushTimer = this.deps.clock.setTimeout(() => {
      this.flushTimer = null;
      return this.flush();
    }, 0);
  }

  private persist(): Promise<void> {
    const run = this.persistChain.then(() => this.deps.storage.save(clone(this.state)));
    this.persistChain = run.catch(() => undefined);
    return run;
  }

  private emit(): void {
    const status = this.status();
    for (const listener of this.listeners) listener(status);
  }
}

function isStorageFull(error: unknown): boolean {
  return (
    error instanceof SyncApiError &&
    error.status === 507 &&
    (error.code === "disk_full" || error.code === "quota_exceeded")
  );
}

function toChangeInput(change: OutboxChange): ChangeInput {
  return {
    changeId: change.changeId,
    bookId: change.bookId,
    kind: change.kind,
    id: change.id,
    baseVersion: change.baseVersion,
    deleted: change.deleted,
    clientTime: change.clientTime,
    payload: change.payload,
  };
}

const localHtmlId = (sha256: string) => "local:html:" + sha256;
const isLocalHtml = (bookId: string) => bookId.startsWith("local:html:");

function localBookToListItem(book: { bookId: string; sha256: string; size: number; format: string; docId?: string; title: string; filename: string }): BookListItem {
  return {
    bookId: book.bookId,
    title: book.title,
    filename: book.filename,
    format: book.format,
    docId: book.docId,
    sha256: book.sha256,
    size: book.size,
    hasBlob: false,
    files: book.sha256 ? [{ sha256: book.sha256, size: book.size, hasBlob: false }] : [],
    version: 0,
    seq: 0,
  };
}
