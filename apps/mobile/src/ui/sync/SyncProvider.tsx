import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { AppState, Linking, Platform } from "react-native";
import type { HighlightRecord, LookupRecord, NoteRecord, WordRecord } from "../../contract/types";
import type { BookShelf } from "../../shared/shelf";
import { readLocalBookBytes } from "../../reader/bookCache";
import { parseBookFormat } from "../../library/catalog";
import { isPairingDeepLink } from "../../sync/pairing";
import { createSecureCredentialStore } from "../../sync/credentials";
import {
  createLiveEngine,
  loadOrCreateDeviceId,
  mergeBookShelf,
  presentStatus,
  unpairedStatus,
} from "../../sync/controller";
import type { BookUploadState, LocalShelfPatch, ReadElsewhere, ReadingPlace, ResumeOffer, SyncEngine } from "../../sync/engine";
import type { PlaceRead } from "../../sync/payload";
import type { LocalRecord, StoredPosition } from "../../sync/storage";
import type { SyncStatus } from "../../sync/status";
import type { BookListItem, ClientKind, Locator, OpenConflict, RegisterBookRequest } from "../../sync/wire";

export interface SyncController {
  status: SyncStatus;
  conflicts: OpenConflict[];
  pairingError: string | null;
  isPaired: boolean;
  pair(url: string): Promise<void>;
  syncNow(): Promise<void>;
  recheckStorage(): Promise<void>;
  retryNow(): Promise<void>;
  ensureBook(input: RegisterBookRequest): Promise<string>;
  /** Track a file added on this phone and queue its upload. `existing` when that SHA-256 is already a book. */
  importBook(input: RegisterBookRequest): Promise<{ bookId: string; existing: boolean }>;
  /** Upload state of books added on this phone, by bookId. Missing means uploaded. */
  uploads: Readonly<Record<string, BookUploadState>>;
  applyLocalShelf(bookId: string, book: RegisterBookRequest, patch: LocalShelfPatch): Promise<void>;
  putHighlight(bookId: string, highlight: HighlightRecord): Promise<void>;
  putNote(bookId: string, note: NoteRecord): Promise<void>;
  putWord?(bookId: string, word: WordRecord): Promise<void>;
  putLookup?(bookId: string, wordId: string, lookup: LookupRecord): Promise<void>;
  deleteWord?(bookId: string, wordId: string): Promise<void>;
  deleteHighlight(bookId: string, highlightId: string): Promise<void>;
  deleteNote(bookId: string, noteId: string): Promise<void>;
  mergeShelf(shelf: BookShelf, bookId: string): BookShelf;
  /** False until the books and changes kept on this phone have been read. */
  ready?: boolean;
  books: BookListItem[];
  unpair(): Promise<void>;
  refreshLibrary(): Promise<void>;
  downloadBook(bookId: string): Promise<{ sha256: string; bytes: Uint8Array; format: string; size: number }>;
  openBook(bookId: string, here?: ReadingPlace): Promise<ResumeOffer | null>;
  updatePosition(bookId: string, locator: Locator, place?: Omit<PlaceRead, "read">): void;
  recordsFor(bookId: string): LocalRecord[];
  latestPosition(bookId: string): StoredPosition | null;
  /** The last place another device was at in this book. */
  readElsewhere?(bookId: string): ReadElsewhere | null;
  conflictsFor(bookId: string, kind: ClientKind, id: string): OpenConflict | null;
}

const SyncContext = createContext<SyncController | null>(null);

export function useSync(): SyncController | null {
  return useContext(SyncContext);
}

export function SyncProvider({ children }: { children: ReactNode }) {
  const engineRef = useRef<SyncEngine | null>(null);
  const startedRef = useRef(false);
  const pendingUrlRef = useRef<string | null>(null);
  // A file opened with Reader can arrive before the engine has loaded; importBook waits for it.
  const [started] = useState(() => {
    let settle: (engine: SyncEngine | null) => void = () => undefined;
    const promise = new Promise<SyncEngine | null>((resolve) => {
      settle = resolve;
    });
    return { promise, settle };
  });
  const [status, setStatus] = useState<SyncStatus>(unpairedStatus);
  const [conflicts, setConflicts] = useState<OpenConflict[]>([]);
  const [pairingError, setPairingError] = useState<string | null>(null);
  const [isPaired, setIsPaired] = useState(false);
  const [books, setBooks] = useState<BookListItem[]>([]);
  const [ready, setReady] = useState(false);
  const [uploads, setUploads] = useState<Record<string, BookUploadState>>({});

  const refresh = useCallback(() => {
    const engine = engineRef.current;
    if (!engine) return;
    setStatus(presentStatus(engine));
    setConflicts(engine.openConflicts());
    setIsPaired(engine.isPaired());
    const listed = engine.listedBooks();
    setBooks(listed);
    const states: Record<string, BookUploadState> = {};
    for (const item of listed) {
      const state = engine.uploadState(item.bookId);
      if (state) states[item.bookId] = state;
    }
    setUploads(states);
  }, []);

  const runCycle = useCallback(async () => {
    const engine = engineRef.current;
    if (!engine?.isPaired()) {
      refresh();
      return;
    }
    await engine.recheckStorage();
    await engine.flush();
    await engine.pull();
    refresh();
  }, [refresh]);

  const pair = useCallback(
    async (url: string) => {
      const engine = engineRef.current;
      if (!engine || !startedRef.current) {
        pendingUrlRef.current = url;
        return;
      }
      try {
        setPairingError(null);
        await engine.pair(url);
        await runCycle();
      } catch (error) {
        setPairingError(error instanceof Error ? error.message : String(error));
        refresh();
      }
    },
    [refresh, runCycle],
  );

  const pairRef = useRef(pair);
  const refreshRef = useRef(refresh);
  useEffect(() => {
    pairRef.current = pair;
    refreshRef.current = refresh;
  }, [pair, refresh]);

  useEffect(() => {
    const credentials = createSecureCredentialStore();
    let cancelled = false;
    let unsubscribe: (() => void) | undefined;
    void (async () => {
      try {
        const deviceId = await loadOrCreateDeviceId(credentials);
        if (cancelled) return;
        const { engine } = createLiveEngine({
          credentials,
          readBookFile: (book) => {
            const format = parseBookFormat(book.format);
            return format ? readLocalBookBytes(book.sha256, format) : Promise.resolve(null);
          },
          device: {
            deviceId,
            name: "Reader phone",
            platform: Platform.OS,
            appVersion: "1.0.0",
          },
        });
        engineRef.current = engine;
        unsubscribe = engine.subscribe(() => {
          if (!cancelled) refreshRef.current();
        });
        await engine.start();
        if (cancelled) {
          engine.stop();
          return;
        }
        startedRef.current = true;
        started.settle(engine);
        setReady(true);
        refreshRef.current();
        const queued = pendingUrlRef.current;
        pendingUrlRef.current = null;
        if (queued) await pairRef.current(queued);
      } catch (error) {
        started.settle(null);
        if (!cancelled) {
          setReady(true);
          setPairingError(error instanceof Error ? error.message : String(error));
          refreshRef.current();
        }
      }
    })();
    return () => {
      cancelled = true;
      startedRef.current = false;
      unsubscribe?.();
      engineRef.current?.stop();
    };
  }, [started]);

  useEffect(() => {
    let lastUrl: string | null = null;
    const takeUrl = (url: string | null | undefined) => {
      if (!url || !isPairingDeepLink(url)) return;
      if (url === lastUrl) return;
      lastUrl = url;
      void pairRef.current(url);
    };
    void Linking.getInitialURL().then(takeUrl).catch(() => {});
    const subscription = Linking.addEventListener("url", (event) => takeUrl(event.url));
    return () => subscription.remove();
  }, []);

  useEffect(() => {
    const subscription = AppState.addEventListener("change", (state) => {
      const engine = engineRef.current;
      if (!engine || !startedRef.current) return;
      if (state === "active") {
        void engine.onForeground().then(
          () => refreshRef.current(),
          () => refreshRef.current(),
        );
      } else if (state === "background") {
        void engine.onBackground().catch(() => {});
      }
    });
    return () => subscription.remove();
  }, []);

  const value = useMemo<SyncController>(() => {
    const withEngine = async (action: (engine: SyncEngine) => Promise<void>) => {
      const engine = engineRef.current;
      if (!engine) return;
      await action(engine);
      refresh();
    };
    return {
      status,
      conflicts,
      pairingError,
      isPaired,
      pair,
      syncNow: () => runCycle(),
      recheckStorage: () =>
        withEngine(async (engine) => {
          await engine.recheckStorage();
        }),
      retryNow: () =>
        withEngine(async (engine) => {
          await engine.retryNow();
        }),
      ensureBook: async (input) => {
        const engine = engineRef.current;
        if (!engine) return `sha256:${input.sha256}`;
        const bookId = await engine.trackBook(input);
        refresh();
        return bookId;
      },
      importBook: async (input) => {
        const engine = await started.promise;
        if (!engine) throw new Error("Sync couldn't start. Restart Reader and try again.");
        const result = await engine.importBook({
          sha256: input.sha256,
          size: input.size,
          format: input.format,
          ...(input.docId ? { docId: input.docId } : {}),
          title: input.title,
          filename: input.filename,
        });
        refresh();
        return result;
      },
      uploads,
      applyLocalShelf: (bookId, book, patch) => {
        const engine = engineRef.current;
        if (!engine) return Promise.resolve();
        return engine.applyLocalShelf(bookId, book, patch).then(() => {
          refresh();
        });
      },
      putHighlight: (bookId, highlight) =>
        withEngine(async (engine) => {
          await engine.putHighlight(bookId, highlight);
        }),
      putNote: (bookId, note) =>
        withEngine(async (engine) => {
          await engine.putNote(bookId, note);
        }),
      putWord: (bookId, word) =>
        withEngine(async (engine) => {
          await engine.putWord(bookId, word);
        }),
      putLookup: (bookId, wordId, lookup) =>
        withEngine(async (engine) => {
          await engine.putLookup(bookId, wordId, lookup);
        }),
      deleteWord: (bookId, wordId) =>
        withEngine(async (engine) => {
          await engine.deleteRecord(bookId, "word", wordId);
        }),
      deleteHighlight: (bookId, highlightId) =>
        withEngine(async (engine) => {
          await engine.deleteHighlight(bookId, highlightId);
        }),
      deleteNote: (bookId, noteId) =>
        withEngine(async (engine) => {
          await engine.deleteRecord(bookId, "note", noteId);
        }),
      mergeShelf: (shelf, bookId) => {
        const engine = engineRef.current;
        return engine ? mergeBookShelf(shelf, engine, bookId) : shelf;
      },
      ready,
      books,
      unpair: () =>
        withEngine(async (engine) => {
          await engine.unpair();
        }),
      refreshLibrary: () =>
        withEngine(async (engine) => {
          await engine.refreshLibrary();
        }),
      downloadBook: async (bookId) => {
        const engine = engineRef.current;
        if (!engine) throw new Error("sync engine is not ready");
        const downloaded = await engine.downloadBookBytes(bookId);
        refresh();
        return downloaded;
      },
      openBook: async (bookId, here) => {
        const engine = engineRef.current;
        if (!engine) return null;
        return engine.openBook(bookId, here);
      },
      updatePosition: (bookId, locator, place) => {
        engineRef.current?.updatePosition(bookId, locator, place);
      },
      recordsFor: (bookId) => engineRef.current?.recordsFor(bookId) ?? [],
      latestPosition: (bookId) => engineRef.current?.latestPosition(bookId) ?? null,
      readElsewhere: (bookId) => engineRef.current?.readElsewhere(bookId) ?? null,
      conflictsFor: (bookId, kind, id) => engineRef.current?.conflictsFor(bookId, kind, id) ?? null,
    };
  }, [books, conflicts, isPaired, pair, pairingError, ready, refresh, runCycle, started, status, uploads]);

  return <SyncContext.Provider value={value}>{children}</SyncContext.Provider>;
}
