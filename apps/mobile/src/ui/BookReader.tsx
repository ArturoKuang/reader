import { useEffect, useRef, useState, type ComponentType, type Ref } from "react";
import AsyncStorage from "@react-native-async-storage/async-storage";
import {
  ActivityIndicator,
  Keyboard,
  KeyboardAvoidingView,
  Linking,
  Platform,
  Pressable,
  Share,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import WebView, { type WebViewMessageEvent, type WebViewProps } from "react-native-webview";
import type { HighlightRecord, MarkRecord, NoteRecord, ReadingLocator, TocItem } from "../contract/types";
import { captureAnchor } from "../highlight/selection";
import { normalizeEpubSection } from "../highlight/epubSection";
import { addHighlight, autoReanchorOnOpen, persistReanchoredHighlight, removeHighlight, saveNote } from "../highlight/store";
import { parseViewerMessage } from "../reader/bridge";
import { recordViewerPerfMark } from "../reader/perfMarks";
import { parseTestSelectUrl, type TestSelectRequest } from "../reader/testSelect";
import { isTestSelectEnabled } from "../shared/devFlags";
import type { HostToViewer, ViewerHighlight } from "../reader/bridge";
import { File } from "expo-file-system";
import { viewerRoot } from "../reader/installViewer";
import { emptyShelf, serializeShelf } from "../shared/shelf";
import { queueShelfWrite, readShelf } from "../reader/shelfWrites";
import type { BookShelf } from "../shared/shelf";
import { makeId } from "../reader/ids";
import { parseProgress, progressKey, serializeProgress, type BookProgress } from "../library/progress";
import type { LibraryBook } from "../library/catalog";
import { strFromU8 } from "fflate";
import { parseMarkdown, renderMarkdownArticle } from "../markdown";
import { epubChapterKey, markdownSectionKey, type LocalShelfPatch } from "../sync/engine";
import { canonicalJson } from "../sync/canonical";
import { useNoteDraft } from "./hooks/useNoteDraft";
import { useSync } from "./sync/SyncProvider";
import { SyncStatusChip } from "./sync/SyncStatusChip";
import { unpairedStatus } from "../sync/controller";
import type { Locator, RegisterBookRequest } from "../sync/wire";
import { useTheme } from "./ThemeProvider";
import { tokens } from "./tokens";
import type { JumpTo } from "./navigation";
import { PositionToast } from "./ResumeToast";
import { applyResume as planResume, priorLocator, type PositionToastView } from "./resumeOffer";
import {
  DEFAULT_SETTINGS,
  parseSettings,
  serializeSettings,
  SETTINGS_STORAGE_KEY,
  type AIProviderId,
  type AppSettings,
  type ReadingAppearance,
} from "../shared/settings";
import {
  emptyHistory,
  findBookmarkAt,
  GLOBAL_MARKS_STORAGE_KEY,
  isGlobalMarkKey,
  parseGlobalMarks,
  recordJump,
  removeBookmark,
  removeMark,
  rotatePage,
  serializeGlobalMarks,
  stepBack,
  stepForward,
  toggleBookmark,
  upsertMark,
  type NavigationHistory,
} from "../shared/marks";
import {
  buildTtsPlan,
  elapsedPlanSeconds,
  firstChunkForPage,
  nextSpeedPreset,
  skipBySeconds,
  totalPlanSeconds,
  type TtsChunk,
} from "../shared/ttsPlanner";
import {
  recordWordLookup,
  toggleWordLearned,
  undoWordLookup,
  updateWordExplanation,
  type WordUndoSnapshot,
} from "../shared/words";
import type { AskTurn, BookContextSlice } from "../shared/aiPrompts";
import { askBookAI, explainWordInContext } from "../reader/aiClient";
import { getConfiguredProviders } from "../reader/aiKeys";
import { extractLookupTerm, lookupDictionaryWord } from "../reader/dictionary";
import { FindBar } from "./reader/FindBar";
import { AppearanceSheet } from "./reader/AppearanceSheet";
import { NavigationSheet, type NavigationTab } from "./reader/NavigationSheet";
import { LookupSheet, type LookupViewState } from "./reader/LookupSheet";
import { AskAISheet, type AskAIViewState } from "./reader/AskAISheet";
import { TTSPlayerBar } from "./reader/TTSPlayerBar";
import { PageNoteSheet } from "./reader/PageNoteSheet";
import {
  clampWpm,
  defaultPacerPreferences,
  PACER_PREFS_KEY,
  parsePacerPreferences,
  serializePacerPreferences,
  type PacerPreferences,
  type PacerRuntimeState,
} from "../reader/pacer";
import { PacerBar } from "./PacerBar";

function byteLengthFromBase64(base64: string): number {
  const padding = base64.endsWith("==") ? 2 : base64.endsWith("=") ? 1 : 0;
  return Math.floor((base64.length * 3) / 4) - padding;
}

function decodeUtf8Base64(base64: string): string {
  const clean = base64.replace(/\s+/g, "");
  const binary = globalThis.atob(clean);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index += 1) {
    bytes[index] = binary.charCodeAt(index);
  }
  return strFromU8(bytes);
}

function sectionIndex(section: string | undefined): number {
  if (!section) return 0;
  const match = /chapter\s+(\d+)/i.exec(section);
  if (match) return Math.max(0, Number(match[1]) - 1);
  return 0;
}

function hexFor(color: number): string {
  return tokens.highlight.palette.find((swatch) => swatch.id === color)?.hex ?? "#F2C94C";
}

function toViewer(highlight: HighlightRecord): ViewerHighlight {
  return {
    id: highlight.id,
    color: highlight.color,
    hex: hexFor(highlight.color),
    opacity: tokens.highlight.opacity,
    quote: highlight.quote,
    prefix: highlight.prefix,
    suffix: highlight.suffix,
    page: highlight.page,
    cfi: highlight.cfi,
    section: highlight.section,
    rects: highlight.rects,
  };
}

/** How long the "Highlight removed · Undo" toast stays up. */
export const UNDO_REMOVE_MS = 8000;

/** What "Remove highlight" took away, so Undo can put both records back where they were. */
interface RemovedHighlight {
  highlight: HighlightRecord;
  highlightIndex: number;
  note: NoteRecord | null;
  noteIndex: number;
}

type ActiveModal =
  | { kind: "none" }
  | { kind: "navigation"; tab: NavigationTab }
  | { kind: "appearance" }
  | { kind: "lookup" }
  | { kind: "ask-ai"; initialPrompt?: string }
  | { kind: "page-note" };

function insertAt<T>(items: readonly T[], index: number, item: T): T[] {
  const next = [...items];
  next.splice(Math.min(Math.max(index, 0), next.length), 0, item);
  return next;
}

function nowMs(): number {
  return Date.now();
}

function fileUri(directoryUri: string, name: string): string {
  return directoryUri.endsWith("/") ? directoryUri + name : `${directoryUri}/${name}`;
}

export function BookReader({
  book,
  loadBase64,
  onBack,
  onOpenNotebook,
  onOpenSettings,
  onJumpGlobalMark,
  jumpTo,
}: {
  book: LibraryBook;
  loadBase64: () => Promise<string>;
  onBack: () => void;
  onOpenNotebook: () => void;
  onOpenSettings?: () => void;
  onJumpGlobalMark?: (mark: MarkRecord) => void;
  jumpTo?: JumpTo;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const syncRef = useRef(sync);
  const insets = useSafeAreaInsets();
  const webRef = useRef<ReaderWebHandle>(null);
  const shelfRef = useRef<BookShelf>(emptyShelf());
  const bookBytesRef = useRef(book.size);
  const jumpRef = useRef(jumpTo);
  const progressRef = useRef<BookProgress | null>(null);
  const openedRef = useRef(false);
  const resumeSettledRef = useRef(false);
  const corpusReadyRef = useRef(false);
  const pendingTestSelectRef = useRef<TestSelectRequest | null>(null);
  const loadBase64Ref = useRef(loadBase64);
  const toastTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const undoTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const loadedRef = useRef(false);
  const backLocatorRef = useRef<Locator | null>(null);
  const corpusSlicesRef = useRef<BookContextSlice[]>([]);
  const ttsChunksRef = useRef<TtsChunk[]>([]);
  const ttsPlayingRef = useRef(false);
  const ttsIndexRef = useRef(0);
  const aiAbortRef = useRef<AbortController | null>(null);
  const lookupUndoRef = useRef<WordUndoSnapshot | null>(null);
  const lookupSourceRef = useRef<{ quote: string; sentence: string; prefix: string; suffix: string; page?: number; cfi?: string; section?: string } | null>(null);
  const lastLocationRef = useRef<{
    format?: string;
    page?: number;
    pageCount?: number;
    section?: string;
    cfi?: string;
    anchor?: string;
    progression?: number;
    scrollFraction?: number;
  }>({});

  const [shelf, setShelf] = useState<BookShelf>(emptyShelf());
  const [uri, setUri] = useState<string | null>(null);
  const [base64, setBase64] = useState<string | null>(null);
  const [workerSource, setWorkerSource] = useState<string | null>(null);
  const [removed, setRemoved] = useState<RemovedHighlight | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [toast, setToast] = useState<PositionToastView | null>(null);
  const [location, setLocation] = useState<{
    page?: number;
    pageCount?: number;
    section?: string;
    cfi?: string;
    anchor?: string;
    scrollFraction?: number;
  }>({});
  const [chromeVisible, setChromeVisible] = useState(true);
  const [toc, setToc] = useState<TocItem[]>([]);
  const [globalMarks, setGlobalMarks] = useState<MarkRecord[]>([]);
  const [history, setHistory] = useState<NavigationHistory>(emptyHistory);
  const [settings, setSettings] = useState<AppSettings>(DEFAULT_SETTINGS);
  const [modal, setModal] = useState<ActiveModal>({ kind: "none" });
  const [pacerOpen, setPacerOpen] = useState(false);
  const [pacerPrefs, setPacerPrefs] = useState<PacerPreferences>(defaultPacerPreferences);
  const [pacerRuntime, setPacerRuntime] = useState<PacerRuntimeState>({
    active: false,
    playing: false,
    wpm: defaultPacerPreferences.wpm,
    effectiveWpm: defaultPacerPreferences.wpm,
    spotlight: defaultPacerPreferences.spotlight,
    rampEnabled: defaultPacerPreferences.rampEnabled,
    sentenceIndex: 0,
    sentenceCount: 0,
  });

  useEffect(() => {
    let cancelled = false;
    void AsyncStorage.getItem(PACER_PREFS_KEY)
      .then((raw) => {
        if (cancelled) return;
        const loaded = parsePacerPreferences(raw);
        setPacerPrefs(loaded);
        setPacerRuntime((current) => ({
          ...current,
          wpm: loaded.wpm,
          effectiveWpm: current.active ? current.effectiveWpm : loaded.wpm,
          spotlight: loaded.spotlight,
          rampEnabled: loaded.rampEnabled,
        }));
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, []);

  function updatePacerPrefs(next: PacerPreferences) {
    const normalized: PacerPreferences = {
      wpm: clampWpm(next.wpm),
      spotlight: next.spotlight,
      rampEnabled: next.rampEnabled,
      rampTargetWpm: clampWpm(next.rampTargetWpm),
    };
    setPacerPrefs(normalized);
    void AsyncStorage.setItem(PACER_PREFS_KEY, serializePacerPreferences(normalized)).catch(() => {});
    if (pacerOpen) {
      send({
        type: "pacer-config",
        wpm: normalized.wpm,
        spotlight: normalized.spotlight,
        rampEnabled: normalized.rampEnabled,
        rampTargetWpm: normalized.rampTargetWpm,
      });
    }
  }

  function togglePacer() {
    if (pacerOpen) {
      setPacerOpen(false);
      send({ type: "pacer-stop" });
      setPacerRuntime((current) => ({ ...current, active: false, playing: false }));
      return;
    }
    setActive(null);
    if (ttsVisible) closeReadAloud();
    setPacerOpen(true);
    send({
      type: "pacer-start",
      wpm: pacerPrefs.wpm,
      spotlight: pacerPrefs.spotlight,
      rampEnabled: pacerPrefs.rampEnabled,
      rampTargetWpm: pacerPrefs.rampTargetWpm,
    });
  }

  function togglePacerPlay() {
    if (!pacerOpen) return;
    if (pacerRuntime.playing) {
      send({ type: "pacer-pause" });
      setPacerRuntime((current) => ({ ...current, playing: false }));
    } else if (pacerRuntime.active) {
      send({ type: "pacer-resume" });
      setPacerRuntime((current) => ({ ...current, playing: true }));
    } else {
      send({
        type: "pacer-start",
        wpm: pacerPrefs.wpm,
        spotlight: pacerPrefs.spotlight,
        rampEnabled: pacerPrefs.rampEnabled,
        rampTargetWpm: pacerPrefs.rampTargetWpm,
      });
    }
  }

  // Find bar state
  const [findOpen, setFindOpen] = useState(false);
  const [findQuery, setFindQuery] = useState("");
  const [findMatches, setFindMatches] = useState({ total: 0, active: 0 });

  // Lookup state
  const [lookupState, setLookupState] = useState<LookupViewState | null>(null);

  // Ask AI state
  const [askProvider, setAskProvider] = useState<AIProviderId>(DEFAULT_SETTINGS.aiProvider);
  const [configuredProviders, setConfiguredProviders] = useState<Record<AIProviderId, boolean>>({
    openai: false,
    anthropic: false,
  });
  const [askFocusQuote, setAskFocusQuote] = useState<string | undefined>(undefined);
  const [askTurns, setAskTurns] = useState<AskTurn[]>([]);
  const [askState, setAskState] = useState<AskAIViewState>({ status: "idle" });

  // Read Aloud (TTS) state
  const [ttsChunks, setTtsChunks] = useState<TtsChunk[]>([]);
  const [ttsVisible, setTtsVisible] = useState(false);
  const [ttsPlaying, setTtsPlaying] = useState(false);
  const [ttsIndex, setTtsIndex] = useState(0);
  const [ttsRate, setTtsRate] = useState(DEFAULT_SETTINGS.ttsRate);
  const [ttsFollow, setTtsFollow] = useState(DEFAULT_SETTINGS.ttsFollowAlong);
  const [ttsError, setTtsError] = useState<string | null>(null);
  const status = sync?.status ?? unpairedStatus;

  function send(message: HostToViewer) {
    const payload = JSON.stringify(message);
    webRef.current?.injectJavaScript(`window.__hostMessage(${JSON.stringify(payload)}); true;`);
  }

  function currentReadingLocator(): ReadingLocator | null {
    const loc = lastLocationRef.current;
    if (book.format === "pdf" && typeof loc.page === "number") {
      return { format: "pdf", page: loc.page };
    }
    if (book.format === "epub" && loc.cfi) {
      return { format: "epub", cfi: loc.cfi, progression: loc.progression };
    }
    if (book.format === "markdown" && loc.anchor) {
      return { format: "markdown", anchor: loc.anchor, progression: loc.progression };
    }
    return null;
  }

  function gotoReadingLocator(target: ReadingLocator, pushHistory = false) {
    if (pushHistory) {
      setHistory((prev) => recordJump(prev, currentReadingLocator()));
    }
    if (target.format === "pdf") send({ type: "goto", page: target.page });
    else if (target.format === "epub") send({ type: "goto", cfi: target.cfi });
    else send({ type: "goto", anchor: target.anchor, progression: target.progression });
  }

  function gotoLocator(locator: Locator) {
    gotoReadingLocator(locator, false);
  }

  /** The sync intent of going from `previous` to `next`, or null when nothing syncable changed. */
  function shelfChange(previous: BookShelf, next: BookShelf): { book: RegisterBookRequest; patch: LocalShelfPatch } | null {
    const prevHighlights = new Map(previous.highlights.map((highlight) => [highlight.id, highlight]));
    const nextHighlights = new Map(next.highlights.map((highlight) => [highlight.id, highlight]));
    const prevNotes = new Map(previous.notes.map((note) => [note.id, note]));
    const nextNotes = new Map(next.notes.map((note) => [note.id, note]));

    const deleteHighlights: string[] = [];
    for (const id of prevHighlights.keys()) {
      if (!nextHighlights.has(id)) deleteHighlights.push(id);
    }
    const deleteNotes: string[] = [];
    for (const id of prevNotes.keys()) {
      if (!nextNotes.has(id) && nextHighlights.has(id)) deleteNotes.push(id);
    }
    const putHighlights = next.highlights.filter((highlight) => {
      const prev = prevHighlights.get(highlight.id);
      return !prev || canonicalJson(prev) !== canonicalJson(highlight);
    });
    const putNotes = next.notes.filter((note) => {
      const prev = prevNotes.get(note.id);
      return !prev || canonicalJson(prev) !== canonicalJson(note);
    });
    if (deleteHighlights.length + deleteNotes.length + putHighlights.length + putNotes.length === 0) return null;
    return {
      book: {
        sha256: book.sha256,
        size: bookBytesRef.current || book.size,
        format: book.format,
        docId: book.docId,
        title: book.title,
        filename: book.filename,
      },
      patch: {
        deleteHighlights,
        deleteNotes,
        putHighlights,
        putNotes,
      },
    };
  }

  /**
   * Shows the change at once, stages it synchronously into the sync engine outbox before any await,
   * and queues the local shelf write after engine persistence on the book's storage lane.
   */
  function commit(next: BookShelf, options?: { skipSync?: boolean }): Promise<void> {
    const previous = shelfRef.current;
    shelfRef.current = next;
    setShelf(next);
    const controller = syncRef.current;
    const change = options?.skipSync || !controller ? null : shelfChange(previous, next);
    const enginePromise = change
      ? controller!.applyLocalShelf(book.fingerprint, change.book, change.patch)
      : undefined;
    return queueShelfWrite(book.fingerprint, serializeShelf(next), enginePromise);
  }

  async function persistProgress(update: Omit<BookProgress, "updatedAt">, locator?: Locator) {
    const next = { ...progressRef.current, ...update, updatedAt: nowMs() };
    progressRef.current = next;
    await AsyncStorage.setItem(progressKey(book.fingerprint), serializeProgress(next));
    if (locator) syncRef.current?.updatePosition(book.fingerprint, locator);
  }

  useEffect(() => {
    syncRef.current = sync;
  }, [sync]);

  useEffect(() => {
    jumpRef.current = jumpTo;
  }, [jumpTo]);

  useEffect(() => {
    loadBase64Ref.current = loadBase64;
  }, [loadBase64]);

  // Load persisted settings, global marks, and AI provider availability
  useEffect(() => {
    let cancelled = false;
    void AsyncStorage.getItem(SETTINGS_STORAGE_KEY)
      .then((raw) => {
        if (cancelled) return;
        const parsed = parseSettings(raw);
        setSettings(parsed);
        setAskProvider(parsed.aiProvider);
        setTtsRate(parsed.ttsRate);
        setTtsFollow(parsed.ttsFollowAlong);
      })
      .catch(() => {});
    void AsyncStorage.getItem(GLOBAL_MARKS_STORAGE_KEY)
      .then((raw) => {
        if (!cancelled) setGlobalMarks(parseGlobalMarks(raw));
      })
      .catch(() => {});
    void getConfiguredProviders()
      .then((map) => {
        if (!cancelled) setConfiguredProviders(map);
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    let cancelled = false;
    void (async () => {
      try {
        const loaded = await readShelf(book.fingerprint);
        const saved = syncRef.current ? syncRef.current.mergeShelf(loaded, book.fingerprint) : loaded;
        const progress = parseProgress(await AsyncStorage.getItem(progressKey(book.fingerprint)));
        const root = await viewerRoot();
        const encoded = await loadBase64Ref.current();
        const worker = book.format === "pdf" ? await new File(root, "pdfjs", "pdf.worker.min.mjs").text() : null;
        if (cancelled) return;
        bookBytesRef.current = byteLengthFromBase64(encoded);
        shelfRef.current = saved;
        loadedRef.current = true;
        progressRef.current = progress;
        openedRef.current = false;
        resumeSettledRef.current = false;
        backLocatorRef.current = null;
        lastLocationRef.current = {};
        corpusReadyRef.current = false;
        pendingTestSelectRef.current = null;
        setShelf(saved);
        setBase64(encoded);
        setWorkerSource(worker);
        const viewerFile =
          book.format === "pdf" ? "pdf.html" : book.format === "epub" ? "epub.html" : "markdown.html";
        setUri(fileUri(root.uri, viewerFile));
      } catch (cause) {
        if (!cancelled) setError(cause instanceof Error ? cause.message : String(cause));
      }
    })();
    return () => {
      cancelled = true;
      loadedRef.current = false;
    };
  }, [book.fingerprint, book.format]);

  useEffect(() => {
    const controller = syncRef.current;
    if (!controller) return;
    if (!loadedRef.current) return;
    const merged = controller.mergeShelf(shelfRef.current, book.fingerprint);
    const serialized = serializeShelf(merged);
    if (serialized === serializeShelf(shelfRef.current)) return;
    shelfRef.current = merged;
    setShelf(merged);
    void queueShelfWrite(book.fingerprint, serialized);
    const payload = JSON.stringify({ type: "restore", highlights: merged.highlights.map(toViewer) });
    webRef.current?.injectJavaScript(`window.__hostMessage(${JSON.stringify(payload)}); true;`);
  }, [book.fingerprint, sync, sync?.isPaired, sync?.status.lastSyncedAt, uri]);

  const {
    activeId,
    draft,
    setDraft,
    setActive,
    flushDraft,
    openSheet,
    dismissSheet,
    leaveReader,
  } = useNoteDraft({ shelfRef, commit, onNotice: setNotice, onBack });

  const active = shelf.highlights.find((highlight) => highlight.id === activeId) ?? null;
  const activeNote = shelf.notes.find((note) => note.id === active?.id);

  useEffect(() => {
    return () => {
      if (toastTimer.current) clearTimeout(toastTimer.current);
      if (undoTimer.current) clearTimeout(undoTimer.current);
      aiAbortRef.current?.abort();
    };
  }, []);

  useEffect(() => {
    if (!isTestSelectEnabled()) return;
    const handleUrl = (url: string) => {
      const request = parseTestSelectUrl(url);
      if (!request) return;
      if (!corpusReadyRef.current) {
        pendingTestSelectRef.current = request;
        return;
      }
      const payload = JSON.stringify({
        type: "select-quote",
        quote: request.quote,
        occurrence: request.occurrence,
        prefix: request.prefix || undefined,
        suffix: request.suffix || undefined,
      } satisfies HostToViewer);
      webRef.current?.injectJavaScript(`window.__hostMessage(${JSON.stringify(payload)}); true;`);
    };
    const subscription = Linking.addEventListener("url", (event) => handleUrl(event.url));
    return () => subscription.remove();
  }, []);

  function openExclusiveModal(next: ActiveModal) {
    if (active) dismissSheet();
    setModal(next);
  }

  function showToast(view: PositionToastView) {
    setToast(view);
    if (toastTimer.current) clearTimeout(toastTimer.current);
    toastTimer.current = setTimeout(() => setToast(null), view.durationMs);
  }

  function flashNotice(text: string) {
    setNotice(text);
  }

  function applyJump(target: JumpTo | undefined) {
    if (!target) return;
    const highlight = target.highlightId
      ? shelfRef.current.highlights.find((item) => item.id === target.highlightId)
      : undefined;
    if (highlight?.page) send({ type: "goto", page: highlight.page });
    else if (highlight?.cfi && book.format === "markdown") send({ type: "goto", anchor: highlight.cfi });
    else if (highlight?.cfi) send({ type: "goto", cfi: highlight.cfi });
    else if (target.locator) gotoLocator(target.locator);
    if (highlight) openSheet(highlight.id);
  }

  async function applyResume() {
    if (openedRef.current) return;
    openedRef.current = true;
    const target = jumpRef.current;
    if (target?.highlightId || target?.locator) {
      resumeSettledRef.current = true;
      applyJump(target);
      return;
    }
    if (book.format === "markdown") {
      resumeSettledRef.current = true;
      return;
    }
    const controller = syncRef.current;
    const saved = progressRef.current;
    const prior = priorLocator(book.format === "pdf" ? "pdf" : "epub", saved);
    const here =
      book.format === "pdf"
        ? { page: saved?.page }
        : book.format === "epub"
          ? { chapterKey: saved?.chapterKey }
          : { anchor: saved?.anchor };
    const offer = controller ? await controller.openBook(book.fingerprint, here) : null;
    const planned = planResume(offer, prior);
    resumeSettledRef.current = true;
    if (planned.jump) {
      backLocatorRef.current = planned.jump;
      gotoLocator(planned.jump);
      if (offer) {
        if (planned.jump.format === "pdf") {
          void persistProgress({ page: planned.jump.page });
        } else if (planned.jump.format === "epub") {
          void persistProgress({
            chapterKey: epubChapterKey(planned.jump.cfi),
            cfi: planned.jump.cfi,
            progression: planned.jump.progression,
          });
        } else {
          void persistProgress({
            anchor: markdownSectionKey(planned.jump.anchor),
            progression: planned.jump.progression,
          });
        }
      }
    }
    if (planned.toast) showToast(planned.toast);
  }

  function updateAppearance(next: ReadingAppearance) {
    const updated: AppSettings = { ...settings, appearance: next };
    setSettings(updated);
    send({ type: "set-appearance", appearance: next });
    void AsyncStorage.setItem(SETTINGS_STORAGE_KEY, serializeSettings(updated)).catch(() => {});
  }

  function rotateCurrentPdfPage(delta: 90 | -90) {
    const pageNum = location.page ?? 1;
    const nextRotations = rotatePage(shelfRef.current.rotations, pageNum, delta);
    const nextShelf: BookShelf = {
      ...shelfRef.current,
      rotations: Object.keys(nextRotations).length > 0 ? nextRotations : undefined,
    };
    void commit(nextShelf, { skipSync: true });
    send({ type: "set-rotations", rotations: nextRotations });
  }

  // --- Read Aloud controls ---
  function speakChunkAt(index: number, rateOverride?: number, followOverride?: boolean) {
    const chunks = ttsChunksRef.current;
    if (chunks.length === 0) {
      setTtsError("No readable text available yet.");
      return;
    }
    const clamped = Math.max(0, Math.min(chunks.length - 1, index));
    const chunk = chunks[clamped]!;
    ttsIndexRef.current = clamped;
    ttsPlayingRef.current = true;
    setTtsIndex(clamped);
    setTtsPlaying(true);
    setTtsError(null);
    send({
      type: "tts-speak",
      text: chunk.text,
      rate: rateOverride ?? ttsRate,
      followAlong: followOverride ?? ttsFollow,
      page: chunk.page,
      chunkIndex: clamped,
    });
  }

  function startReadAloud() {
    if (pacerOpen) togglePacer();
    setTtsVisible(true);
    const startAt =
      book.format === "pdf" && typeof location.page === "number"
        ? firstChunkForPage(ttsChunksRef.current, location.page)
        : ttsIndexRef.current;
    speakChunkAt(startAt);
  }

  function togglePlayPause() {
    if (ttsPlayingRef.current) {
      ttsPlayingRef.current = false;
      setTtsPlaying(false);
      send({ type: "tts-stop" });
    } else {
      speakChunkAt(ttsIndexRef.current);
    }
  }

  function skipTts(deltaSeconds: number) {
    const nextIdx = skipBySeconds(ttsChunksRef.current, ttsIndexRef.current, deltaSeconds, ttsRate);
    ttsIndexRef.current = nextIdx;
    setTtsIndex(nextIdx);
    if (ttsPlayingRef.current) speakChunkAt(nextIdx);
  }

  function cycleTtsSpeed() {
    const nextRate = nextSpeedPreset(ttsRate);
    setTtsRate(nextRate);
    const updated: AppSettings = { ...settings, ttsRate: nextRate };
    setSettings(updated);
    void AsyncStorage.setItem(SETTINGS_STORAGE_KEY, serializeSettings(updated)).catch(() => {});
    if (ttsPlayingRef.current) speakChunkAt(ttsIndexRef.current, nextRate);
  }

  function closeReadAloud() {
    ttsPlayingRef.current = false;
    setTtsPlaying(false);
    setTtsVisible(false);
    send({ type: "tts-stop" });
  }

  // --- Word Lookup ---
  async function startWordLookup(source: {
    quote: string;
    sentence: string;
    prefix: string;
    suffix: string;
    page?: number;
    cfi?: string;
    section?: string;
  }, forceRefresh = false) {
    const term = extractLookupTerm(source.quote);
    if (!term) return;
    lookupSourceRef.current = source;
    const locLabel = source.page ? `p. ${source.page}` : source.section || "";
    const existing = (shelfRef.current.words ?? []).find((w) => w.word.toLowerCase() === term.toLowerCase());

    let wordEntry = existing;
    if (!forceRefresh) {
      const occurrence = {
        id: makeId("l"),
        quote: term,
        prefix: source.prefix,
        suffix: source.suffix,
        ...(typeof source.page === "number" ? { page: source.page } : {}),
        ...(source.cfi ? { cfi: source.cfi } : {}),
        ...(source.section ? { section: source.section } : {}),
        sentence: source.sentence || source.quote,
        date: new Date().toISOString(),
        extras: {},
      };
      const recorded = recordWordLookup(shelfRef.current.words ?? [], {
        word: term,
        definition: existing?.definition ?? "",
        explanation: existing?.explanation,
        explanationProvider: existing?.explanationProvider,
        pronunciation: existing?.pronunciation,
        partOfSpeech: existing?.partOfSpeech,
        occurrence,
      });
      lookupUndoRef.current = recorded.undo;
      wordEntry = recorded.entry;
      void commit({ ...shelfRef.current, words: recorded.words }, { skipSync: true });
      void syncRef.current?.putWord?.(book.fingerprint, recorded.entry);
      void syncRef.current?.putLookup?.(book.fingerprint, recorded.entry.id, occurrence);
    }

    const wordId = wordEntry?.id ?? `w_${term.toLowerCase()}`;
    const lookupCount = wordEntry?.lookups.length ?? 1;
    const learned = wordEntry?.learned ?? false;

    setLookupState({
      status: "loading",
      word: term,
      wordId,
      sentence: source.sentence || source.quote,
      locationLabel: locLabel,
      lookupCount,
      learned,
      canUndo: lookupUndoRef.current !== null,
    });
    openExclusiveModal({ kind: "lookup" });

    const dict = await lookupDictionaryWord(term);
    let definition = dict.definition || existing?.definition || "";
    let explanation = forceRefresh ? undefined : existing?.explanation;
    let explanationProvider = forceRefresh ? undefined : existing?.explanationProvider;

    const aiExplain = await explainWordInContext({
      word: term,
      sentence: source.sentence || source.quote,
      bookTitle: book.title,
      locationLabel: locLabel,
      settings,
    }).catch(() => null);

    if (aiExplain) {
      explanation = aiExplain.explanation;
      explanationProvider = aiExplain.provider === "anthropic" ? "Claude" : "OpenAI";
    }

    if (definition || explanation) {
      const updatedWords = updateWordExplanation(shelfRef.current.words ?? [], wordId, {
        definition,
        explanation,
        explanationProvider,
        pronunciation: dict.pronunciation,
        partOfSpeech: dict.partOfSpeech,
      });
      void commit({ ...shelfRef.current, words: updatedWords }, { skipSync: true });
      const latestWord = updatedWords.find((w) => w.id === wordId);
      if (latestWord) void syncRef.current?.putWord?.(book.fingerprint, latestWord);
      setLookupState({
        status: "ready",
        word: dict.word || term,
        wordId,
        pronunciation: dict.pronunciation,
        partOfSpeech: dict.partOfSpeech,
        definition,
        explanation,
        explanationProvider,
        sentence: source.sentence || source.quote,
        locationLabel: locLabel,
        lookupCount,
        learned,
        canUndo: lookupUndoRef.current !== null,
      });
    } else {
      setLookupState({
        status: "fallback",
        word: term,
        wordId,
        sentence: source.sentence || source.quote,
        locationLabel: locLabel,
        lookupCount,
        learned,
        canUndo: lookupUndoRef.current !== null,
      });
    }
  }

  function undoLookupSave() {
    const undo = lookupUndoRef.current;
    if (!undo) return;
    lookupUndoRef.current = null;
    const restored = undoWordLookup(shelfRef.current.words ?? [], undo);
    void commit({ ...shelfRef.current, words: restored }, { skipSync: true });
    if (!undo.previous) void syncRef.current?.deleteWord?.(book.fingerprint, undo.wordId);
    else void syncRef.current?.putWord?.(book.fingerprint, undo.previous);
    setModal({ kind: "none" });
    setLookupState(null);
    flashNotice("Lookup undone");
  }

  function toggleLookupLearned() {
    if (!lookupState) return;
    const updated = toggleWordLearned(shelfRef.current.words ?? [], lookupState.wordId);
    void commit({ ...shelfRef.current, words: updated }, { skipSync: true });
    const latest = updated.find((w) => w.id === lookupState.wordId);
    if (latest) void syncRef.current?.putWord?.(book.fingerprint, latest);
    setLookupState({ ...lookupState, learned: !lookupState.learned });
  }

  // --- Ask AI ---
  async function openAskAI(focus?: string, initialPrompt?: string) {
    setAskFocusQuote(focus);
    const readyMap = await getConfiguredProviders().catch(() => configuredProviders);
    setConfiguredProviders(readyMap);
    const hasCurrent = readyMap[askProvider];
    const other: AIProviderId = askProvider === "openai" ? "anthropic" : "openai";
    const chosenProvider = hasCurrent ? askProvider : readyMap[other] ? other : askProvider;
    setAskProvider(chosenProvider);
    setAskState(readyMap.openai || readyMap.anthropic ? { status: "idle" } : { status: "unconfigured" });
    openExclusiveModal({ kind: "ask-ai", initialPrompt });
  }

  async function submitAskAI(question: string) {
    aiAbortRef.current?.abort();
    const abort = new AbortController();
    aiAbortRef.current = abort;
    setAskState({ status: "asking", question });
    try {
      const result = await askBookAI({
        bookTitle: book.title,
        slices: corpusSlicesRef.current,
        currentPage: location.page,
        currentSection: location.section,
        question,
        focusQuote: askFocusQuote,
        locationLabel: pageLabel,
        history: askTurns,
        settings,
        providerOverride: askProvider,
        signal: abort.signal,
      });
      const turn: AskTurn = {
        id: makeId("ai"),
        question,
        answer: result.answer,
        provider: result.provider,
        model: result.model,
        contextNote: result.contextNote,
        focusQuote: askFocusQuote,
        locationLabel: pageLabel,
        createdAt: new Date().toISOString(),
      };
      setAskTurns((prev) => [...prev, turn]);
      setAskState({ status: "idle" });
    } catch (cause) {
      if (abort.signal.aborted) {
        setAskState({ status: "idle" });
        return;
      }
      setAskState({
        status: "error",
        message: cause instanceof Error ? cause.message : String(cause),
        lastQuestion: question,
      });
    }
  }

  function saveAskTurnAsNote(turn: AskTurn) {
    const noteId = makeId("n");
    const now = new Date().toISOString();
    const note: NoteRecord = {
      id: noteId,
      quote: turn.focusQuote || turn.question,
      prefix: "",
      suffix: "",
      ...(typeof location.page === "number" ? { page: location.page } : {}),
      ...(location.cfi ? { cfi: location.cfi } : {}),
      ...(location.section ? { section: location.section } : {}),
      created: now,
      updated: now,
      ai: true,
      provider: turn.provider === "anthropic" ? "Claude" : "OpenAI",
      scope: turn.focusQuote ? "passage" : "book",
      body: `Q: ${turn.question}\n\n${turn.answer}`,
      extras: {},
    };
    void commit({ ...shelfRef.current, notes: [note, ...shelfRef.current.notes] });
    setAskTurns((prev) => prev.map((item) => (item.id === turn.id ? { ...item, savedNoteId: noteId } : item)));
    flashNotice("AI answer saved to notes");
  }

  function saveStandalonePageNote(body: string) {
    const now = new Date().toISOString();
    const note: NoteRecord = {
      id: makeId("n"),
      quote: "",
      prefix: "",
      suffix: "",
      ...(typeof location.page === "number" ? { page: location.page } : {}),
      ...(location.cfi ? { cfi: location.cfi } : {}),
      ...(location.section ? { section: location.section } : {}),
      created: now,
      updated: now,
      ai: false,
      scope: "page",
      body,
      extras: {},
    };
    void commit({ ...shelfRef.current, notes: [note, ...shelfRef.current.notes] });
    flashNotice("Page note saved");
  }

  // --- Bookmarks & Marks ---
  const currentBookmarks = shelf.bookmarks ?? [];
  const currentLocalMarks = shelf.marks ?? [];
  const isBookmarked = !!findBookmarkAt(currentBookmarks, location);

  function handleToggleBookmark() {
    const label =
      book.format === "pdf" && location.page
        ? `Page ${location.page}`
        : location.section || pageLabel || "Bookmark";
    const result = toggleBookmark(shelfRef.current.bookmarks ?? [], {
      id: makeId("bm"),
      label,
      page: location.page,
      cfi: location.cfi,
      anchor: location.anchor,
      section: location.section,
      scrollFraction: location.scrollFraction,
      created: new Date().toISOString(),
    });
    void commit({ ...shelfRef.current, bookmarks: result.bookmarks }, { skipSync: true });
    flashNotice(result.added ? `Bookmarked ${label}` : "Bookmark removed");
  }

  function handleDeleteBookmark(id: string) {
    const next = removeBookmark(shelfRef.current.bookmarks ?? [], id);
    void commit({ ...shelfRef.current, bookmarks: next }, { skipSync: true });
  }

  function handleSetMark(key: string, label?: string) {
    const isGlobal = isGlobalMarkKey(key);
    const mark: MarkRecord = {
      key,
      isGlobal,
      bookId: book.fingerprint,
      bookTitle: book.title,
      ...(label ? { label } : {}),
      ...(typeof location.page === "number" ? { page: location.page } : {}),
      ...(location.cfi ? { cfi: location.cfi } : {}),
      ...(location.anchor ? { anchor: location.anchor } : {}),
      ...(location.section ? { section: location.section } : {}),
      ...(typeof location.scrollFraction === "number" ? { scrollFraction: location.scrollFraction } : {}),
      updated: new Date().toISOString(),
    };
    if (isGlobal) {
      const nextGlobal = upsertMark(globalMarks, mark);
      setGlobalMarks(nextGlobal);
      void AsyncStorage.setItem(GLOBAL_MARKS_STORAGE_KEY, serializeGlobalMarks(nextGlobal)).catch(() => {});
    } else {
      const nextLocal = upsertMark(shelfRef.current.marks ?? [], mark);
      void commit({ ...shelfRef.current, marks: nextLocal }, { skipSync: true });
    }
    flashNotice(`Mark ${key} set`);
  }

  function handleJumpMark(mark: MarkRecord) {
    if (mark.isGlobal && mark.bookId !== book.fingerprint) {
      onJumpGlobalMark?.(mark);
      return;
    }
    setHistory((prev) => recordJump(prev, currentReadingLocator()));
    if (typeof mark.page === "number") send({ type: "goto", page: mark.page });
    else if (mark.cfi) send({ type: "goto", cfi: mark.cfi });
    else if (mark.anchor) send({ type: "goto", anchor: mark.anchor, progression: mark.scrollFraction });
    else if (typeof mark.scrollFraction === "number") send({ type: "goto", scrollFraction: mark.scrollFraction });
    flashNotice(`Jumped to mark ${mark.key}`);
  }

  function handleDeleteMark(mark: MarkRecord) {
    if (mark.isGlobal) {
      const next = removeMark(globalMarks, mark.key);
      setGlobalMarks(next);
      void AsyncStorage.setItem(GLOBAL_MARKS_STORAGE_KEY, serializeGlobalMarks(next)).catch(() => {});
    } else {
      const next = removeMark(shelfRef.current.marks ?? [], mark.key);
      void commit({ ...shelfRef.current, marks: next }, { skipSync: true });
    }
  }

  function handleStepBack() {
    const stepped = stepBack(history, currentReadingLocator());
    if (!stepped.target) return;
    setHistory(stepped.history);
    gotoReadingLocator(stepped.target, false);
  }

  function handleStepForward() {
    const stepped = stepForward(history, currentReadingLocator());
    if (!stepped.target) return;
    setHistory(stepped.history);
    gotoReadingLocator(stepped.target, false);
  }

  function onViewerMessage(raw: string) {
    const message = parseViewerMessage(raw);
    if (!message) return;
    if (message.type === "ready") {
      if (!base64) return;
      if (book.format === "pdf") {
        if (!workerSource) return;
        send({ type: "open-pdf", base64, workerSource });
      } else if (book.format === "epub") {
        send({ type: "open-epub", base64 });
      } else {
        try {
          const source = decodeUtf8Base64(base64);
          const model = parseMarkdown(source, book.filename);
          const html = renderMarkdownArticle(model);
          setToc(
            model.headings.map((heading) => ({
              id: heading.id,
              label: heading.title,
              level: heading.level,
              anchorId: heading.id,
            })),
          );
          send({ type: "open-markdown", html, title: model.title || book.title });
        } catch (cause) {
          setError(cause instanceof Error ? cause.message : String(cause));
        }
      }
      send({ type: "set-appearance", appearance: settings.appearance });
      if (book.format === "pdf" && shelfRef.current.rotations) {
        send({ type: "set-rotations", rotations: shelfRef.current.rotations });
      }
      return;
    }
    if (message.type === "toc") {
      setToc(message.items);
      return;
    }
    if (message.type === "find-result") {
      setFindMatches({ total: message.total, active: message.active });
      return;
    }
    if (message.type === "tts-event") {
      if (message.state === "ended" && ttsPlayingRef.current) {
        const nextIdx = message.chunkIndex + 1;
        if (nextIdx < ttsChunksRef.current.length) {
          speakChunkAt(nextIdx);
        } else {
          ttsPlayingRef.current = false;
          setTtsPlaying(false);
        }
      } else if (message.state === "error") {
        ttsPlayingRef.current = false;
        setTtsPlaying(false);
        setTtsError(message.message ?? "Read Aloud unavailable");
      }
      return;
    }
    if (message.type === "tap-center") {
      if (modal.kind === "none" && !active && !findOpen) {
        setChromeVisible((prev) => !prev);
      }
      return;
    }
    if (message.type === "perf") {
      recordViewerPerfMark({
        mark: message.mark,
        format: message.format,
        bookId: book.id,
        durationMs: message.durationMs,
        pageCount: message.pageCount,
        sectionCount: message.sectionCount,
        recordedAt: new Date().toISOString(),
      });
      return;
    }
    if (message.type === "corpus") {
      corpusReadyRef.current = true;
      corpusSlicesRef.current = message.slices.map((s, idx) => ({
        label: s.section || (s.page ? `Page ${s.page}` : `Section ${idx + 1}`),
        text: s.text,
        page: s.page,
      }));
      const plannedChunks = buildTtsPlan(message.slices);
      ttsChunksRef.current = plannedChunks;
      setTtsChunks(plannedChunks);
      const current = shelfRef.current;
      const restored = autoReanchorOnOpen(current.highlights, current.notes, message.slices);
      const next =
        restored.reanchoredIds.length > 0
          ? { ...current, highlights: restored.highlights, notes: restored.notes }
          : current;
      // SYNC_SPEC §3.2: automatic re-anchors on open stay local until the user edits the record.
      if (restored.reanchoredIds.length > 0) void commit(next, { skipSync: true });
      send({ type: "restore", highlights: next.highlights.map(toViewer) });
      if (book.format === "pdf" && next.rotations) {
        send({ type: "set-rotations", rotations: next.rotations });
      }
      void applyResume();
      const pendingSelect = pendingTestSelectRef.current;
      if (pendingSelect && isTestSelectEnabled()) {
        pendingTestSelectRef.current = null;
        send({
          type: "select-quote",
          quote: pendingSelect.quote,
          occurrence: pendingSelect.occurrence,
          prefix: pendingSelect.prefix || undefined,
          suffix: pendingSelect.suffix || undefined,
        });
      }
      return;
    }
    if (message.type === "location") {
      if (!resumeSettledRef.current) return;
      const held = backLocatorRef.current;
      if (held) {
        const arrived =
          held.format === "pdf"
            ? message.format === "pdf" && message.page === held.page
            : held.format === "epub"
              ? message.format === "epub" &&
                (message.cfi === held.cfi ||
                  (typeof message.cfi === "string" && epubChapterKey(message.cfi) === epubChapterKey(held.cfi)))
              : message.format === "markdown" &&
                markdownSectionKey(message.anchor) === markdownSectionKey(held.anchor);
        if (!arrived) return;
        backLocatorRef.current = null;
      }
      const prevLocation = lastLocationRef.current;
      if (message.format === "pdf") {
        if (
          prevLocation.format === "pdf" &&
          prevLocation.page === message.page &&
          prevLocation.pageCount === message.pageCount
        ) {
          return;
        }
        lastLocationRef.current = {
          format: "pdf",
          page: message.page,
          pageCount: message.pageCount,
        };
        setLocation({
          page: message.page,
          pageCount: message.pageCount,
        });
        void persistProgress(
          { page: message.page, pageCount: message.pageCount },
          { format: "pdf", page: message.page },
        );
      } else if (message.format === "epub") {
        if (
          prevLocation.format === "epub" &&
          prevLocation.section === message.section &&
          prevLocation.cfi === message.cfi &&
          prevLocation.progression === message.progression
        ) {
          return;
        }
        lastLocationRef.current = {
          format: "epub",
          section: message.section,
          cfi: message.cfi,
          progression: message.progression,
        };
        setLocation({
          section: message.section,
          cfi: message.cfi,
        });
        if (typeof message.cfi === "string") {
          void persistProgress(
            { chapterKey: epubChapterKey(message.cfi), cfi: message.cfi, progression: message.progression },
            { format: "epub", cfi: message.cfi, progression: message.progression },
          );
        }
      } else {
        const normalizedAnchor = markdownSectionKey(message.anchor);
        if (
          prevLocation.format === "markdown" &&
          prevLocation.section === message.section &&
          prevLocation.anchor === normalizedAnchor &&
          prevLocation.progression === message.progression
        ) {
          return;
        }
        lastLocationRef.current = {
          format: "markdown",
          section: message.section,
          anchor: normalizedAnchor,
          progression: message.progression,
          scrollFraction: message.progression,
        };
        setLocation({
          section: message.section,
          anchor: normalizedAnchor,
          scrollFraction: message.progression,
        });
        void persistProgress(
          { anchor: normalizedAnchor, progression: message.progression },
          { format: "markdown", anchor: normalizedAnchor, progression: message.progression },
        );
      }
      return;
    }
    if (message.type === "error") {
      setError(message.message);
      return;
    }
    if (message.type === "pacer-state") {
      setPacerRuntime({
        active: message.active,
        playing: message.playing,
        wpm: message.wpm,
        effectiveWpm: message.effectiveWpm,
        spotlight: message.spotlight,
        rampEnabled: message.rampEnabled,
        sentenceIndex: message.sentenceIndex,
        sentenceCount: message.sentenceCount,
      });
      return;
    }
    if (message.type === "selection") {
      const anchor = captureAnchor(
        message.before + message.quote + message.after,
        message.before.length,
        message.before.length + message.quote.length,
        message.page,
        book.format === "epub" ? normalizeEpubSection(message.section, sectionIndex(message.section)) : message.section,
      );
      if (!anchor.quote.trim()) return;
      const color = shelfRef.current.lastColor;
      const added = addHighlight(
        shelfRef.current.highlights,
        { ...anchor, cfi: message.cfi, rects: message.rects },
        color,
        makeId("h"),
      );
      const next = { ...shelfRef.current, highlights: added.highlights, lastColor: color };
      void commit(next);
      if (added.entry) {
        send({ type: "paint", highlight: toViewer(added.entry) });
        setModal({ kind: "none" });
        openSheet(added.entry.id);
        setNotice(null);
      }
      return;
    }
    if (message.type === "open-highlight") {
      if (shelfRef.current.highlights.some((highlight) => highlight.id === message.id)) {
        setModal({ kind: "none" });
        openSheet(message.id);
        setNotice(null);
      }
      return;
    }
    if (message.type === "located") {
      const persisted = persistReanchoredHighlight(
        shelfRef.current.highlights,
        shelfRef.current.notes,
        message,
      );
      if (!persisted) return;
      if (!message.found) {
        setNotice("The quote was not found.");
        return;
      }
      const updated = persisted.highlights.find((highlight) => highlight.id === message.id);
      void commit(
        { ...shelfRef.current, highlights: persisted.highlights, notes: persisted.notes },
        { skipSync: message.reason === "restore" },
      );
      if (updated) send({ type: "paint", highlight: toViewer(updated) });
      if (message.reason !== "restore") {
        setNotice(book.format === "pdf" ? `Re-anchored on page ${updated?.page ?? "?"}` : "Re-anchored by quote");
      }
    }
  }

  function chooseColor(color: number) {
    Keyboard.dismiss();
    const targetId = active?.id;
    if (!targetId) return;
    const current = shelfRef.current;
    const highlights = current.highlights.map((highlight) =>
      highlight.id === targetId ? { ...highlight, color } : highlight,
    );
    const next = { ...current, highlights, lastColor: color };
    void commit(next);
    const updated = highlights.find((highlight) => highlight.id === targetId);
    if (updated) send({ type: "paint", highlight: toViewer(updated) });
  }

  function saveActiveNote() {
    const targetId = active?.id;
    if (!targetId) return;
    const current = shelfRef.current;
    const saved = saveNote(current.highlights, current.notes, targetId, draft, new Date().toISOString());
    if (!saved) return;
    void commit({ ...current, highlights: saved.highlights, notes: saved.notes });
    setNotice(draft.trim() ? "Note saved as its own record" : "Note removed");
  }

  function removeActive() {
    const targetId = active?.id;
    if (!targetId) return;
    flushDraft();
    const latest = shelfRef.current;
    const highlightIndex = latest.highlights.findIndex((highlight) => highlight.id === targetId);
    if (highlightIndex < 0) return;
    const noteIndex = latest.notes.findIndex((note) => note.id === targetId);
    const snapshot: RemovedHighlight = {
      highlight: latest.highlights[highlightIndex]!,
      highlightIndex,
      note: noteIndex >= 0 ? latest.notes[noteIndex]! : null,
      noteIndex,
    };
    const next = removeHighlight(latest.highlights, latest.notes, targetId);
    void commit({ ...latest, highlights: next.highlights, notes: next.notes });
    send({ type: "remove", id: targetId });
    setActive(null);
    setDraft("");
    setNotice(null);
    setRemoved(snapshot);
    if (undoTimer.current) clearTimeout(undoTimer.current);
    undoTimer.current = setTimeout(() => setRemoved(null), UNDO_REMOVE_MS);
  }

  function undoRemove() {
    if (undoTimer.current) clearTimeout(undoTimer.current);
    undoTimer.current = null;
    const snapshot = removed;
    setRemoved(null);
    if (!snapshot) return;
    const current = shelfRef.current;
    if (current.highlights.some((highlight) => highlight.id === snapshot.highlight.id)) return;
    const highlights = insertAt(current.highlights, snapshot.highlightIndex, snapshot.highlight);
    const notes =
      snapshot.note && !current.notes.some((note) => note.id === snapshot.note?.id)
        ? insertAt(current.notes, snapshot.noteIndex, snapshot.note)
        : current.notes;
    void commit({ ...current, highlights, notes });
    send({ type: "paint", highlight: toViewer(snapshot.highlight) });
  }

  const pageLabel =
    book.format === "pdf" && location.page
      ? location.pageCount
        ? `p. ${location.page} of ${location.pageCount}`
        : `p. ${location.page}`
      : location.section ||
        (book.format === "epub" ? "EPUB" : book.format === "markdown" ? "Markdown" : book.format.toUpperCase());

  const currentRotation = location.page ? shelf.rotations?.[String(location.page)] ?? 0 : 0;

  return (
    <View style={[styles.reader, { backgroundColor: palette.canvas }]}>
      {chromeVisible ? (
        <View style={[styles.header, { backgroundColor: palette.canvas, borderBottomColor: palette.line }]}>
          <Pressable
            testID="reader-library"
            accessibilityLabel="Library"
            onPress={() => {
              closeReadAloud();
              leaveReader(onBack);
            }}
            style={styles.back}
          >
            <Text style={[styles.buttonLabelDark, { color: palette.ink }]}>‹</Text>
          </Pressable>
          <Text testID="reader-title" style={[styles.readerTitle, { color: palette.ink }]} numberOfLines={1}>
            {book.title}
          </Text>
          {book.format === "pdf" || book.format === "epub" ? (
            <Pressable
              testID="reader-pacer-toggle"
              accessibilityRole="button"
              accessibilityLabel={pacerOpen ? "Close Silent Pacer" : "Open Silent Pacer"}
              accessibilityState={{ selected: pacerOpen }}
              onPress={togglePacer}
              style={styles.back}
            >
              <Text style={[styles.notebookLabel, { color: pacerOpen ? palette.accent : palette.ink }]}>Pace</Text>
            </Pressable>
          ) : null}
          <Pressable
            testID="reader-notebook"
            accessibilityLabel="Notebook"
            onPress={() => leaveReader(onOpenNotebook)}
            style={styles.back}
          >
            <Text style={[styles.notebookLabel, { color: palette.accent }]}>Notebook</Text>
          </Pressable>
          <SyncStatusChip status={status} />
        </View>
      ) : null}

      {findOpen ? (
        <FindBar
          query={findQuery}
          total={findMatches.total}
          active={findMatches.active}
          onChangeQuery={(value) => {
            setFindQuery(value);
            send({ type: "find", query: value });
          }}
          onPrev={() => send({ type: "find-step", direction: "prev" })}
          onNext={() => send({ type: "find-step", direction: "next" })}
          onClose={() => {
            setFindOpen(false);
            setFindQuery("");
            setFindMatches({ total: 0, active: 0 });
            send({ type: "find-clear" });
          }}
        />
      ) : null}

      {error ? (
        <Text testID="reader-error" style={[styles.error, { color: palette.statusError }]}>
          {error}
        </Text>
      ) : null}

      <View style={styles.surface}>
        {uri && base64 && (book.format !== "pdf" || workerSource) ? (
          <ReaderWeb
            testID="reader-surface"
            style={styles.web}
            originWhitelist={["*"]}
            source={{ uri }}
            allowFileAccess
            allowFileAccessFromFileURLs
            allowUniversalAccessFromFileURLs
            allowingReadAccessToURL={uri.slice(0, uri.lastIndexOf("/") + 1)}
            onMessage={(event: WebViewMessageEvent) => onViewerMessage(event.nativeEvent.data)}
            ref={webRef}
          />
        ) : (
          <ActivityIndicator style={styles.spinner} color={palette.accent} />
        )}

        {notice ? (
          <Text
            testID="reader-notice"
            style={[styles.notice, { backgroundColor: palette.ink, color: palette.paper }]}
          >
            {notice}
          </Text>
        ) : null}

        {!chromeVisible ? (
          <Text
            style={[styles.pageLabel, { bottom: insets.bottom + 8, color: palette.muted }]}
            testID="reader-position"
          >
            {pageLabel}
          </Text>
        ) : null}

        {pacerOpen && !active ? (
          <PacerBar
            prefs={pacerPrefs}
            runtime={pacerRuntime}
            bottomInset={insets.bottom + (chromeVisible ? 58 : 0)}
            onTogglePlay={togglePacerPlay}
            onStepSentence={(delta) => send({ type: "pacer-step", delta })}
            onChangeWpm={(wpm) => updatePacerPrefs({ ...pacerPrefs, wpm })}
            onToggleSpotlight={() => updatePacerPrefs({ ...pacerPrefs, spotlight: !pacerPrefs.spotlight })}
            onToggleRamp={() => updatePacerPrefs({ ...pacerPrefs, rampEnabled: !pacerPrefs.rampEnabled })}
            onClose={togglePacer}
          />
        ) : null}
        {toast ? (
          <PositionToast
            toast={toast}
            onAction={() => {
              if (toastTimer.current) clearTimeout(toastTimer.current);
              const prior = toast.locator;
              setToast(null);
              if (!prior) return;
              backLocatorRef.current = prior;
              gotoLocator(prior);
              if (prior.format === "pdf") {
                setLocation((current) => ({ ...current, page: prior.page }));
                void persistProgress({ page: prior.page }, prior);
              } else if (prior.format === "epub") {
                setLocation((current) => ({ ...current, cfi: prior.cfi }));
                void persistProgress(
                  { chapterKey: epubChapterKey(prior.cfi), cfi: prior.cfi, progression: prior.progression },
                  prior,
                );
              } else {
                const normalized = markdownSectionKey(prior.anchor);
                setLocation((current) => ({ ...current, anchor: normalized }));
                void persistProgress(
                  { anchor: normalized, progression: prior.progression },
                  { format: "markdown", anchor: normalized, progression: prior.progression },
                );
              }
            }}
            onDismiss={() => setToast(null)}
          />
        ) : null}

        {removed ? (
          <View
            testID="undo-remove-toast"
            style={[styles.undoToast, { bottom: insets.bottom + 72, backgroundColor: palette.ink }]}
          >
            <Text style={[styles.undoLead, { color: palette.paper }]}>
              {removed.note ? "Highlight and note removed" : "Highlight removed"}
            </Text>
            <Pressable
              testID="undo-remove-highlight"
              accessibilityRole="button"
              accessibilityLabel="Undo remove highlight"
              onPress={undoRemove}
              style={styles.undoButton}
            >
              <Text style={[styles.undoAction, { color: palette.paper }]}>Undo</Text>
            </Pressable>
          </View>
        ) : null}

        {/* Read Aloud Floating Bar */}
        {ttsVisible ? (
          <View style={styles.ttsAnchor} pointerEvents="box-none">
            <TTSPlayerBar
              state={{
                visible: ttsVisible,
                playing: ttsPlaying,
                chunkIndex: ttsIndex,
                totalChunks: ttsChunks.length,
                elapsedSeconds: elapsedPlanSeconds(ttsChunks, ttsIndex, ttsRate),
                totalSeconds: totalPlanSeconds(ttsChunks, ttsRate),
                rate: ttsRate,
                followAlong: ttsFollow,
                previewText: ttsChunks[ttsIndex]?.text ?? "",
                error: ttsError,
              }}
              onPlayPause={togglePlayPause}
              onSkipBack={() => skipTts(-15)}
              onSkipForward={() => skipTts(15)}
              onCycleSpeed={cycleTtsSpeed}
              onToggleFollow={() => setTtsFollow((prev) => !prev)}
              onClose={closeReadAloud}
            />
          </View>
        ) : null}

        {/* Highlight & Selection Sheet */}
        {active ? (
          <KeyboardAvoidingView
            style={styles.sheetOverlay}
            behavior={Platform.OS === "ios" ? "padding" : undefined}
            pointerEvents="box-none"
          >
            <Pressable
              testID="highlight-sheet-backdrop"
              accessibilityLabel="Dismiss highlight sheet"
              onPress={dismissSheet}
              style={[styles.backdrop, { backgroundColor: palette.backdrop }]}
            />
            <View
              testID="highlight-sheet"
              style={[
                styles.sheet,
                { backgroundColor: palette.paper, borderTopColor: palette.line, paddingBottom: insets.bottom + 12 },
              ]}
            >
              <Pressable onPress={() => Keyboard.dismiss()} accessibilityLabel="Dismiss handle">
                <View style={[styles.handle, { backgroundColor: palette.line }]} />
              </Pressable>
              <Pressable onPress={() => Keyboard.dismiss()} accessibilityRole="button" accessibilityLabel="Highlight heading">
                <Text style={[styles.cardHeading, { color: palette.ink }]}>Highlight</Text>
              </Pressable>
              <Text style={[styles.quote, { color: palette.ink }]} numberOfLines={3}>
                “{active.quote}”
              </Text>
              <Text style={[styles.sheetCaption, { color: palette.muted }]}>
                {active.page ? `Page ${active.page}` : active.section ? active.section : "No location hint"}
                {activeNote ? " · note attached" : ""}
              </Text>

              {/* Selection Bar Quick Actions (Look Up, Ask AI, Copy) */}
              <View style={[styles.selectionQuickRow, { borderColor: palette.line }]}>
                <Pressable
                  testID="highlight-lookup"
                  accessibilityRole="button"
                  accessibilityLabel="Look up word"
                  onPress={() => {
                    const target = active;
                    dismissSheet();
                    void startWordLookup({
                      quote: target.quote,
                      sentence: `${target.prefix}${target.quote}${target.suffix}`.trim(),
                      prefix: target.prefix,
                      suffix: target.suffix,
                      page: target.page,
                      cfi: target.cfi,
                      section: target.section,
                    });
                  }}
                  style={[styles.quickToolBtn, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.quickToolLabel, { color: palette.ink }]}>Look Up</Text>
                </Pressable>
                <Pressable
                  testID="highlight-ask-ai"
                  accessibilityRole="button"
                  accessibilityLabel="Ask AI about this passage"
                  onPress={() => {
                    const quote = active.quote;
                    dismissSheet();
                    void openAskAI(quote);
                  }}
                  style={[styles.quickToolBtn, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.quickToolLabel, { color: palette.ink }]}>Ask AI</Text>
                </Pressable>
                <Pressable
                  testID="highlight-share-quote"
                  accessibilityRole="button"
                  accessibilityLabel="Copy or share quote"
                  onPress={() => void Share.share({ message: `“${active.quote}” — ${book.title}` })}
                  style={[styles.quickToolBtn, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.quickToolLabel, { color: palette.ink }]}>Share</Text>
                </Pressable>
              </View>

              <View style={styles.swatches}>
                {tokens.highlight.palette.map((swatch) => (
                  <Pressable
                    key={swatch.id}
                    accessibilityLabel={swatch.name}
                    testID={`highlight-color-${swatch.id}`}
                    onPress={() => chooseColor(swatch.id)}
                    style={[
                      styles.swatch,
                      { backgroundColor: swatch.hex },
                      active.color === swatch.id ? [styles.swatchOn, { borderColor: palette.ink }] : null,
                    ]}
                  />
                ))}
              </View>
              <TextInput
                testID="highlight-note-input"
                accessibilityLabel="Write a note"
                multiline
                onChangeText={setDraft}
                placeholder="Write a note…"
                placeholderTextColor={palette.muted}
                style={[styles.input, { backgroundColor: palette.subtle, color: palette.ink, borderColor: palette.line }]}
                value={draft}
              />
              <View style={styles.actions}>
                <Pressable
                  testID="save-note"
                  accessibilityLabel={draft.trim().length === 0 && activeNote ? "Remove note" : "Save note"}
                  onPress={saveActiveNote}
                  style={[styles.button, { backgroundColor: palette.accent }]}
                >
                  <Text style={[styles.buttonLabel, { color: palette.accentInk }]}>
                    {draft.trim().length === 0 && activeNote ? "Remove note" : "Save note"}
                  </Text>
                </Pressable>
                <Pressable
                  testID="remove-highlight"
                  accessibilityLabel="Remove highlight"
                  onPress={removeActive}
                  style={[styles.buttonSecondary, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.buttonLabelDark, { color: palette.ink }]}>Remove highlight</Text>
                </Pressable>
              </View>
            </View>
          </KeyboardAvoidingView>
        ) : null}

        {/* Navigation Sheet (TOC, Bookmarks, Marks, Go to Page) */}
        {modal.kind === "navigation" ? (
          <NavigationSheet
            initialTab={modal.tab}
            format={book.format}
            page={location.page}
            pageCount={location.pageCount}
            toc={toc}
            bookmarks={currentBookmarks}
            localMarks={currentLocalMarks}
            globalMarks={globalMarks}
            isCurrentBookmarked={isBookmarked}
            onJumpToc={(item) => {
              setHistory((prev) => recordJump(prev, currentReadingLocator()));
              if (typeof item.page === "number") send({ type: "goto", page: item.page });
              else if (item.cfi) send({ type: "goto", cfi: item.cfi });
              else if (item.href) send({ type: "goto", href: item.href });
              else if (item.anchorId) send({ type: "goto", anchorId: item.anchorId });
            }}
            onJumpPage={(pageNum) => {
              setHistory((prev) => recordJump(prev, currentReadingLocator()));
              send({ type: "goto", page: pageNum });
            }}
            onToggleBookmark={handleToggleBookmark}
            onJumpBookmark={(bm) => {
              setHistory((prev) => recordJump(prev, currentReadingLocator()));
              if (typeof bm.page === "number") send({ type: "goto", page: bm.page });
              else if (bm.cfi) send({ type: "goto", cfi: bm.cfi });
              else if (bm.anchor) send({ type: "goto", anchor: bm.anchor, progression: bm.scrollFraction });
              else if (typeof bm.scrollFraction === "number") send({ type: "goto", scrollFraction: bm.scrollFraction });
            }}
            onDeleteBookmark={handleDeleteBookmark}
            onSetMark={handleSetMark}
            onJumpMark={handleJumpMark}
            onDeleteMark={handleDeleteMark}
            onClose={() => setModal({ kind: "none" })}
          />
        ) : null}

        {/* Appearance Sheet (Themes, Fonts, Size, Spacing, Margins, Justify, PDF Layout/Zoom/Rotation) */}
        {modal.kind === "appearance" ? (
          <AppearanceSheet
            format={book.format}
            appearance={settings.appearance}
            currentRotation={currentRotation}
            onChange={updateAppearance}
            onRotatePdf={book.format === "pdf" ? rotateCurrentPdfPage : undefined}
            onClose={() => setModal({ kind: "none" })}
          />
        ) : null}

        {/* Word Lookup Sheet */}
        {modal.kind === "lookup" && lookupState ? (
          <LookupSheet
            state={lookupState}
            onRefresh={() => {
              if (lookupSourceRef.current) void startWordLookup(lookupSourceRef.current, true);
            }}
            onUndoSave={undoLookupSave}
            onToggleLearned={toggleLookupLearned}
            onAskAI={() => {
              const word = lookupState.word;
              const sentence = lookupState.sentence;
              setModal({ kind: "none" });
              void openAskAI(sentence || word, `How is “${word}” used in this passage?`);
            }}
            onClose={() => setModal({ kind: "none" })}
          />
        ) : null}

        {/* Ask AI Sheet (Editorial Margin Scholar) */}
        {modal.kind === "ask-ai" ? (
          <AskAISheet
            state={askState}
            provider={askProvider}
            configuredProviders={configuredProviders}
            modelLabel={askProvider === "anthropic" ? settings.anthropicModel : settings.openaiModel}
            focusQuote={askFocusQuote}
            locationLabel={pageLabel}
            turns={askTurns}
            initialPrompt={modal.initialPrompt}
            onSelectProvider={(p) => {
              setAskProvider(p);
              if (configuredProviders[p]) setAskState({ status: "idle" });
              else if (!configuredProviders.openai && !configuredProviders.anthropic) setAskState({ status: "unconfigured" });
            }}
            onUnpinFocus={() => setAskFocusQuote(undefined)}
            onAsk={(q) => void submitAskAI(q)}
            onStop={() => aiAbortRef.current?.abort()}
            onClear={() => setAskTurns([])}
            onSaveAsNote={saveAskTurnAsNote}
            onOpenSettings={() => {
              setModal({ kind: "none" });
              if (onOpenSettings) leaveReader(onOpenSettings);
            }}
            onClose={() => setModal({ kind: "none" })}
          />
        ) : null}

        {/* Standalone Page Note Sheet */}
        {modal.kind === "page-note" ? (
          <PageNoteSheet
            locationLabel={pageLabel}
            onSave={saveStandalonePageNote}
            onClose={() => setModal({ kind: "none" })}
          />
        ) : null}
      </View>

      {/* Mobile-Friendly Thumb-Zone Bottom Reading Toolbar */}
      {chromeVisible ? (
        <View
          testID="reader-bottom-bar"
          style={[
            styles.bottomBar,
            {
              backgroundColor: palette.canvas,
              borderTopColor: palette.line,
              paddingBottom: Math.max(insets.bottom, 6),
            },
          ]}
        >
          <View style={styles.bottomStatusRow}>
            {history.back.length > 0 || history.forward.length > 0 ? (
              <View style={styles.historyRow}>
                <Pressable
                  testID="reader-history-back"
                  accessibilityRole="button"
                  accessibilityLabel="Jump back"
                  disabled={history.back.length === 0}
                  onPress={handleStepBack}
                  style={[styles.historyBtn, history.back.length === 0 && styles.dimmed]}
                >
                  <Text style={[styles.historyLabel, { color: palette.accent }]}>← Back</Text>
                </Pressable>
                {history.forward.length > 0 ? (
                  <Pressable
                    testID="reader-history-forward"
                    accessibilityRole="button"
                    accessibilityLabel="Jump forward"
                    onPress={handleStepForward}
                    style={styles.historyBtn}
                  >
                    <Text style={[styles.historyLabel, { color: palette.accent }]}>Forward →</Text>
                  </Pressable>
                ) : null}
              </View>
            ) : (
              <View />
            )}
            <Text style={[styles.footerPosition, { color: palette.inkSecondary }]} testID="reader-position">
              {pageLabel}
            </Text>
          </View>

          <View style={styles.toolbarRow}>
            <Pressable
              testID="reader-tool-contents"
              accessibilityRole="button"
              accessibilityLabel="Contents, bookmarks and marks"
              onPress={() => openExclusiveModal({ kind: "navigation", tab: "contents" })}
              style={styles.toolBtn}
            >
              <Text style={[styles.toolGlyph, { color: palette.ink }]}>☰</Text>
              <Text style={[styles.toolLabel, { color: palette.inkSecondary }]}>Contents</Text>
            </Pressable>

            <Pressable
              testID="reader-tool-bookmark"
              accessibilityRole="button"
              accessibilityLabel={isBookmarked ? "Remove bookmark" : "Bookmark page"}
              accessibilityState={{ selected: isBookmarked }}
              onPress={handleToggleBookmark}
              style={styles.toolBtn}
            >
              <Text style={[styles.toolGlyph, { color: isBookmarked ? palette.accent : palette.ink }]}>
                {isBookmarked ? "★" : "☆"}
              </Text>
              <Text style={[styles.toolLabel, { color: isBookmarked ? palette.accent : palette.inkSecondary }]}>
                Mark
              </Text>
            </Pressable>

            <Pressable
              testID="reader-tool-find"
              accessibilityRole="button"
              accessibilityLabel="Find in book"
              onPress={() => {
                setModal({ kind: "none" });
                setFindOpen((prev) => !prev);
              }}
              style={styles.toolBtn}
            >
              <Text style={[styles.toolGlyph, { color: findOpen ? palette.accent : palette.ink }]}>⌕</Text>
              <Text style={[styles.toolLabel, { color: findOpen ? palette.accent : palette.inkSecondary }]}>Find</Text>
            </Pressable>

            <Pressable
              testID="reader-tool-appearance"
              accessibilityRole="button"
              accessibilityLabel="Reading appearance"
              onPress={() => openExclusiveModal({ kind: "appearance" })}
              style={styles.toolBtn}
            >
              <Text style={[styles.toolGlyph, { color: palette.ink }]}>Aa</Text>
              <Text style={[styles.toolLabel, { color: palette.inkSecondary }]}>Style</Text>
            </Pressable>

            <Pressable
              testID="reader-tool-tts"
              accessibilityRole="button"
              accessibilityLabel="Read Aloud"
              onPress={() => {
                if (ttsVisible) closeReadAloud();
                else startReadAloud();
              }}
              style={styles.toolBtn}
            >
              <Text style={[styles.toolGlyph, { color: ttsVisible ? palette.accent : palette.ink }]}>▶</Text>
              <Text style={[styles.toolLabel, { color: ttsVisible ? palette.accent : palette.inkSecondary }]}>
                Listen
              </Text>
            </Pressable>

            <Pressable
              testID="reader-tool-page-note"
              accessibilityRole="button"
              accessibilityLabel="Add page note"
              onPress={() => openExclusiveModal({ kind: "page-note" })}
              style={styles.toolBtn}
            >
              <Text style={[styles.toolGlyph, { color: palette.ink }]}>✎</Text>
              <Text style={[styles.toolLabel, { color: palette.inkSecondary }]}>Note</Text>
            </Pressable>

            <Pressable
              testID="reader-tool-ask-ai"
              accessibilityRole="button"
              accessibilityLabel="Ask AI"
              onPress={() => void openAskAI(undefined)}
              style={styles.toolBtn}
            >
              <Text style={[styles.toolGlyph, { color: palette.accent }]}>?</Text>
              <Text style={[styles.toolLabel, { color: palette.accent }]}>Ask AI</Text>
            </Pressable>
          </View>
        </View>
      ) : null}
    </View>
  );
}

type ReaderWebHandle = { injectJavaScript: (script: string) => void };

const ReaderWeb = WebView as unknown as ComponentType<WebViewProps & { ref?: Ref<ReaderWebHandle> }>;

const styles = StyleSheet.create({
  reader: { flex: 1 },
  header: {
    flexDirection: "row",
    alignItems: "center",
    gap: 8,
    paddingHorizontal: 14,
    paddingVertical: 6,
    borderBottomWidth: 1,
  },
  back: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, justifyContent: "center" },
  readerTitle: { flex: 1, fontSize: 15, fontWeight: "600" },
  notebookLabel: { fontSize: 14, fontWeight: "600" },
  surface: { flex: 1, position: "relative" },
  web: { flex: 1, backgroundColor: "transparent" },
  spinner: { marginTop: 48 },
  error: { paddingHorizontal: 14, paddingVertical: 8, fontSize: 14 },
  notice: {
    position: "absolute",
    top: 12,
    alignSelf: "center",
    paddingHorizontal: 14,
    paddingVertical: 8,
    borderRadius: 999,
    fontSize: 13,
    fontWeight: "500",
    overflow: "hidden",
    zIndex: 15,
  },
  pageLabel: {
    position: "absolute",
    alignSelf: "center",
    fontSize: 12,
    fontVariant: ["tabular-nums"],
  },
  ttsAnchor: {
    position: "absolute",
    left: 0,
    right: 0,
    bottom: 6,
    zIndex: 12,
  },
  undoToast: {
    position: "absolute",
    left: 14,
    right: 14,
    borderRadius: 12,
    paddingLeft: 14,
    paddingRight: 6,
    paddingVertical: 4,
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    zIndex: 16,
  },
  undoLead: { fontSize: 14, flexShrink: 1 },
  undoButton: {
    minWidth: tokens.touchTarget,
    minHeight: tokens.touchTarget,
    paddingHorizontal: 12,
    alignItems: "center",
    justifyContent: "center",
  },
  undoAction: { fontSize: 14, fontWeight: "700" },
  sheetOverlay: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0, justifyContent: "flex-end", zIndex: 20 },
  backdrop: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0 },
  sheet: {
    borderTopLeftRadius: tokens.radius.sheet,
    borderTopRightRadius: tokens.radius.sheet,
    borderTopWidth: 1,
    paddingHorizontal: 16,
    paddingTop: 10,
    gap: 10,
  },
  handle: { width: 36, height: 4, borderRadius: 2, alignSelf: "center", marginBottom: 4 },
  cardHeading: { fontSize: tokens.type.heading.size, fontWeight: tokens.type.heading.weight },
  quote: { fontFamily: "serif", fontSize: tokens.type.quote.size, lineHeight: tokens.type.quote.lineHeight },
  sheetCaption: { fontSize: 12 },
  selectionQuickRow: { flexDirection: "row", gap: 8 },
  quickToolBtn: {
    flex: 1,
    minHeight: 38,
    borderRadius: 10,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 8,
  },
  quickToolLabel: { fontSize: 13, fontWeight: "600" },
  swatches: { flexDirection: "row", justifyContent: "space-between", gap: 8 },
  swatch: {
    flex: 1,
    height: tokens.touchTarget,
    borderRadius: 10,
    borderWidth: 2,
    borderColor: "transparent",
  },
  swatchOn: { borderWidth: 2.5 },
  input: {
    minHeight: 72,
    maxHeight: 140,
    borderRadius: 10,
    borderWidth: 1,
    paddingHorizontal: 12,
    paddingVertical: 10,
    fontSize: 16,
    textAlignVertical: "top",
  },
  actions: { flexDirection: "row", gap: 10 },
  button: {
    flex: 1,
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 12,
  },
  buttonSecondary: {
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 14,
  },
  buttonLabel: { fontSize: 15, fontWeight: "600" },
  buttonLabelDark: { fontSize: 15, fontWeight: "600" },
  bottomBar: {
    borderTopWidth: 1,
    paddingTop: 4,
    paddingHorizontal: 6,
  },
  bottomStatusRow: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    paddingHorizontal: 8,
    paddingBottom: 2,
  },
  historyRow: { flexDirection: "row", gap: 10 },
  historyBtn: { minHeight: 28, justifyContent: "center" },
  historyLabel: { fontSize: 12, fontWeight: "600" },
  dimmed: { opacity: 0.4 },
  footerPosition: { fontSize: 12, fontVariant: ["tabular-nums"] },
  toolbarRow: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
  },
  toolBtn: {
    flex: 1,
    minHeight: tokens.touchTarget,
    alignItems: "center",
    justifyContent: "center",
    gap: 1,
  },
  toolGlyph: { fontSize: 16, fontWeight: "600" },
  toolLabel: { fontSize: 11, fontWeight: "500" },
});
