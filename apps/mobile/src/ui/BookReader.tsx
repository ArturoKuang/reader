import { useCallback, useEffect, useMemo, useRef, useState, type ComponentType, type Ref } from "react";
import AsyncStorage from "@react-native-async-storage/async-storage";
import {
  ActivityIndicator,
  AppState,
  Keyboard,
  Linking,
  Pressable,
  Share,
  StyleSheet,
  Text,
  useColorScheme,
  useWindowDimensions,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import WebView, { type WebViewMessageEvent, type WebViewProps } from "react-native-webview";
import type { HighlightRecord, MarkRecord, NoteRecord, ReadingLocator, TocItem } from "../contract/types";
import { captureAnchor } from "../highlight/selection";
import { normalizeEpubSection } from "../highlight/epubSection";
import { addHighlight, autoReanchorOnOpen, persistReanchoredHighlight, removeHighlight } from "../highlight/store";
import { parseViewerMessage } from "../reader/bridge";
import { recordViewerPerfMark } from "../reader/perfMarks";
import { parseTestSelectUrl, type TestSelectRequest } from "../reader/testSelect";
import { isTestSelectEnabled } from "../shared/devFlags";
import type { CardAnchor, HostToViewer, ViewerHighlight, ViewerLocationMessage } from "../reader/bridge";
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
import { useAppSettings } from "./AppSettingsProvider";
import { paletteFor, tokens } from "./tokens";
import { serif } from "./typography";
import { ORIGINAL_ARTICLE_DARK_BACKGROUND, readingThemes } from "../shared/readingThemes";
import type { JumpTo } from "./navigation";
import { PositionToast } from "./ResumeToast";
import { applyResume as planResume, priorLocator, type PositionToastView } from "./resumeOffer";
import type { AppSettings, ReadingAppearance } from "../shared/settings";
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
import type { TextSlice } from "../highlight/locate";
import { Icon } from "./Icon";
import {
  recordWordLookup,
  toggleWordLearned,
  undoWordLookup,
  updateWordDefinition,
  type WordUndoSnapshot,
} from "../shared/words";
import { extractLookupTerm, lookupDictionaryWord, lookupSentence } from "../reader/dictionary";
import { HighlightCard } from "./reader/HighlightCard";
import { PassageCard, type CardHandle } from "./reader/PassageCard";
import { TutorCard } from "./reader/TutorCard";
import { Slide } from "./CardMotion";
import { stopPronunciation } from "./PronounceWord";
import { FindBar } from "./reader/FindBar";
import { AppearanceSheet } from "./reader/AppearanceSheet";
import { NavigationSheet, type NavigationTab } from "./reader/NavigationSheet";
import { LookupSheet, type LookupViewState } from "./reader/LookupSheet";
import { Narration, type NarrationPosition } from "./reader/Narration";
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

function viewerHighlights(shelf: BookShelf): ViewerHighlight[] {
  const notes = new Set(shelf.notes.map((note) => note.id));
  return shelf.highlights.map((highlight) => toViewer(highlight, notes.has(highlight.id)));
}

function toViewer(highlight: HighlightRecord, hasNote = false): ViewerHighlight {
  return {
    hasNote,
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
  | { kind: "tutor"; from: "note" | "word" }
  | { kind: "page-note"; label: string; page?: number; cfi?: string; section?: string };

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
  backLabel,
  loadBase64,
  onBack,
  onOpenNotebook,
  onJumpGlobalMark,
  jumpTo,
}: {
  book: LibraryBook;
  backLabel?: string;
  loadBase64: () => Promise<string>;
  onBack: () => void;
  onOpenNotebook: () => void;
  onJumpGlobalMark?: (mark: MarkRecord) => void;
  jumpTo?: JumpTo;
}) {
  const controller = useSync();
  const sync = book.format === "html" ? null : controller;
  const isArticle = book.format === "markdown" || book.format === "html";
  const { palette: appPalette } = useTheme();
  const { width, fontScale } = useWindowDimensions();
  const syncRef = useRef(sync);
  const insets = useSafeAreaInsets();
  const webRef = useRef<ReaderWebHandle>(null);
  const shelfRef = useRef<BookShelf>(emptyShelf());
  const bookBytesRef = useRef(book.size);
  const jumpRef = useRef(jumpTo);
  const progressRef = useRef<BookProgress | null>(null);
  const openedRef = useRef(false);
  const resumeSettledRef = useRef(false);
  const pendingLocation = useRef<ViewerLocationMessage | null>(null);
  const corpusReadyRef = useRef(false);
  const pendingTestSelectRef = useRef<TestSelectRequest | null>(null);
  const loadBase64Ref = useRef(loadBase64);
  const toastTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const undoTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const loadedRef = useRef(false);
  const backLocatorRef = useRef<Locator | null>(null);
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
  const { settings, ready: settingsReady, updateSettings } = useAppSettings();
  const theme = readingThemes[settings.appearance.theme];
  const systemScheme = useColorScheme();
  const customPaper = settingsReady && theme.id !== "original";
  const palette = customPaper ? paletteFor(theme.isDark ? "dark" : "light") : appPalette;
  const chromePaper = customPaper ? theme.background : palette.paper;
  const wideHeader = width / fontScale >= 390;
  let backgroundColor = theme.background;
  if (!settingsReady) backgroundColor = palette.canvas;
  else if (book.format === "pdf") backgroundColor = theme.canvas;
  else if (isArticle && theme.id === "original" && systemScheme === "dark") {
    backgroundColor = ORIGINAL_ARTICLE_DARK_BACKGROUND;
  }
  const card = useRef<CardHandle>(null);
  const [passageId, setPassageId] = useState<string | null>(null);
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
    openExclusiveModal({ kind: "none" });
    waitingForPosition.current = false;
    setTtsPosition(null);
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
  const lookupRequest = useRef(0);
  const [lookupState, setLookupState] = useState<LookupViewState | null>(null);

  // Read Aloud (TTS) state
  const [slices, setSlices] = useState<TextSlice[]>([]);
  const articleUnavailable = useMemo(
    () => isArticle && !slices.some((slice) => /\S/.test(slice.text)),
    [isArticle, slices],
  );
  const canPace = slices.length > 0 && !articleUnavailable;
  const [ttsPosition, setTtsPosition] = useState<NarrationPosition | null>(null);
  const waitingForPosition = useRef(false);
  const status = sync?.status ?? unpairedStatus;

  const send = useCallback((message: HostToViewer) => {
    const payload = JSON.stringify(message);
    webRef.current?.injectJavaScript(`window.__hostMessage(${JSON.stringify(payload)}); true;`);
  }, []);

  useEffect(() => {
    if (!pacerOpen) return;
    const subscription = AppState.addEventListener("change", (state) => {
      if (state !== "active") send({ type: "pacer-pause" });
    });
    return () => subscription.remove();
  }, [pacerOpen, send]);

  function currentReadingLocator(): ReadingLocator | null {
    const loc = lastLocationRef.current;
    if (book.format === "pdf" && typeof loc.page === "number") {
      return { format: "pdf", page: loc.page };
    }
    if (book.format === "epub" && loc.cfi) {
      return { format: "epub", cfi: loc.cfi, progression: loc.progression };
    }
    if (isArticle && loc.anchor) {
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
    if (previous.notes !== next.notes) {
      const before = new Set(previous.notes.map((note) => note.id));
      const after = new Set(next.notes.map((note) => note.id));
      for (const h of next.highlights) {
        if (before.has(h.id) !== after.has(h.id)) {
          send({ type: "paint", highlight: toViewer(h, after.has(h.id)) });
        }
      }
    }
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

  // Load global marks
  useEffect(() => {
    let cancelled = false;
    void AsyncStorage.getItem(GLOBAL_MARKS_STORAGE_KEY)
      .then((raw) => {
        if (!cancelled) setGlobalMarks(parseGlobalMarks(raw));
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
        pendingLocation.current = null;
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
    const payload = JSON.stringify({ type: "restore", highlights: viewerHighlights(merged) });
    webRef.current?.injectJavaScript(`window.__hostMessage(${JSON.stringify(payload)}); true;`);
  }, [book.fingerprint, sync, sync?.isPaired, sync?.status.lastSyncedAt, uri]);

  const {
    activeId,
    draft,
    setDraft,
    setActive,
    flushDraft,
    saveDraft,
    openSheet,
    dismissSheet,
    leaveReader,
  } = useNoteDraft({ shelfRef, commit, onNotice: setNotice, onBack: modal.kind === "none" ? onBack : backFromModal });

  const active = shelf.highlights.find((highlight) => highlight.id === activeId) ?? null;
  const activeNote = shelf.notes.find((note) => note.id === active?.id);
  const passage = shelf.highlights.find((highlight) => highlight.id === passageId);
  const followedId = active?.id ?? (modal.kind === "lookup" || modal.kind === "tutor" ? passage?.id : undefined);
  const followsWord = modal.kind === "lookup" || (modal.kind === "tutor" && modal.from === "word");

  useEffect(() => {
    if (!followedId) return;
    send({ type: "follow-card", id: followedId, word: followsWord });
    return () => send({ type: "follow-card", id: null });
  }, [followedId, followsWord, send]);

  useEffect(() => {
    if (!notice) return;
    const timeout = setTimeout(() => setNotice(null), 3200);
    return () => clearTimeout(timeout);
  }, [notice]);

  useEffect(() => {
    return () => {
      if (toastTimer.current) clearTimeout(toastTimer.current);
      if (undoTimer.current) clearTimeout(undoTimer.current);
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

  function openHighlight(id: string, anchor?: CardAnchor) {
    setModal({ kind: "none" });
    setPassageId(id);
    card.current?.move(anchor ?? null);
    if (activeId !== id) openSheet(id);
    setNotice(null);
  }

  function closeModal() {
    Keyboard.dismiss();
    if (modal.kind === "tutor" && modal.from === "word" && lookupState) {
      setModal({ kind: "lookup" });
      return;
    }
    setModal({ kind: "none" });
    if (modal.kind === "tutor" && passage) openSheet(passage.id);
  }

  function backFromModal() {
    closeModal();
    if (modal.kind === "lookup" && passage) openSheet(passage.id);
  }

  function keepTutorAnswer(body: string) {
    if (!passage || !body.trim()) return;
    Keyboard.dismiss();
    setModal({ kind: "none" });
    openSheet(passage.id, { tutorAnswer: body });
  }

  function openExclusiveModal(next: ActiveModal) {
    Keyboard.dismiss();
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
    else if (highlight?.cfi && isArticle) send({ type: "goto", anchor: highlight.cfi });
    else if (highlight?.cfi) send({ type: "goto", cfi: highlight.cfi });
    else if (target.locator) gotoLocator(target.locator);
    if (highlight) openHighlight(highlight.id);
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
    if (isArticle) {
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
    if (!loadedRef.current) return;
    const planned = planResume(offer, prior);
    const waiting = pendingLocation.current;
    pendingLocation.current = null;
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
    // PDF can post its only initial position before the async resume decision.
    // Discard it on a remote jump so it never overwrites the remote position.
    if (waiting && !planned.jump) receivePosition(waiting);
    if (planned.toast) showToast(planned.toast);
  }

  function updateAppearance(next: ReadingAppearance) {
    updateSettings({ ...settings, appearance: next });
    send({ type: "set-appearance", appearance: next });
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
  function startNarration() {
    stopPronunciation();
    openExclusiveModal({ kind: "none" });
    if (!isArticle) {
      setTtsPosition(location);
      return;
    }
    waitingForPosition.current = true;
    send({ type: "tts-position" });
  }

  function updateSpeech(change: Partial<Pick<AppSettings, "ttsRate" | "ttsFollowAlong">>) {
    updateSettings({ ...settings, ...change });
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
    if (!term) {
      flashNotice("Select a word to look it up.");
      return;
    }
    const request = ++lookupRequest.current;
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
    if (request !== lookupRequest.current) return;
    const currentLearned = shelfRef.current.words?.find((w) => w.id === wordId)?.learned ?? learned;
    const definition = dict.definition || existing?.definition || "";
    if (definition) {
      const updatedWords = updateWordDefinition(shelfRef.current.words ?? [], wordId, {
        definition,
        pronunciation: dict.pronunciation ?? existing?.pronunciation,
        partOfSpeech: dict.partOfSpeech ?? existing?.partOfSpeech,
      });
      void commit({ ...shelfRef.current, words: updatedWords }, { skipSync: true });
      const latestWord = updatedWords.find((w) => w.id === wordId);
      if (latestWord) void syncRef.current?.putWord?.(book.fingerprint, latestWord);
      setLookupState({
        status: "ready",
        word: dict.word || term,
        wordId,
        pronunciation: dict.pronunciation ?? existing?.pronunciation,
        partOfSpeech: dict.partOfSpeech ?? existing?.partOfSpeech,
        definition,
        sentence: source.sentence || source.quote,
        locationLabel: locLabel,
        lookupCount,
        learned: currentLearned,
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
        learned: currentLearned,
        canUndo: lookupUndoRef.current !== null,
      });
    }
  }

  function undoLookupSave() {
    const undo = lookupUndoRef.current;
    if (!undo) return;
    lookupRequest.current++;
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

  function saveStandalonePageNote(body: string) {
    if (modal.kind !== "page-note") return;
    const now = new Date().toISOString();
    const note: NoteRecord = {
      id: makeId("n"),
      quote: "",
      prefix: "",
      suffix: "",
      ...(typeof modal.page === "number" ? { page: modal.page } : {}),
      ...(modal.cfi ? { cfi: modal.cfi } : {}),
      ...(modal.section ? { section: modal.section } : {}),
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

  function receivePosition(message: ViewerLocationMessage) {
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
        scrollFraction: message.progression,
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
  }

  function onViewerMessage(raw: string) {
    const message = parseViewerMessage(raw);
    if (!message) return;
    if (message.type === "card-position") {
      if (message.id === followedId) card.current?.move(message.anchor);
      return;
    }
    if (message.type === "ready") {
      if (!base64) return;
      send({ type: "set-appearance", appearance: settings.appearance });
      if (book.format === "pdf") {
        if (!workerSource) return;
        send({ type: "open-pdf", base64, workerSource });
      } else if (book.format === "epub") {
        send({ type: "open-epub", base64 });
      } else {
        try {
          const source = decodeUtf8Base64(base64);
          if (book.format === "html") {
            const saved = jumpRef.current ? null : progressRef.current;
            send({
              type: "open-html", source, title: book.title,
              anchor: saved?.progression === undefined ? saved?.anchor : undefined,
              progression: saved?.progression,
            });
          } else {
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
          }
        } catch (cause) {
          setError(cause instanceof Error ? cause.message : String(cause));
        }
      }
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
      setSlices(message.slices.map((slice) => (
        slice.playbackText ? { ...slice, text: slice.playbackText } : slice
      )));
      const current = shelfRef.current;
      const restored = autoReanchorOnOpen(current.highlights, current.notes, message.slices);
      const next =
        restored.reanchoredIds.length > 0
          ? { ...current, highlights: restored.highlights, notes: restored.notes }
          : current;
      // SYNC_SPEC §3.2: automatic re-anchors on open stay local until the user edits the record.
      if (restored.reanchoredIds.length > 0) void commit(next, { skipSync: true });
      send({ type: "restore", highlights: viewerHighlights(next) });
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
      if (resumeSettledRef.current) receivePosition(message);
      else if (openedRef.current) pendingLocation.current = message;
      return;
    }
    if (message.type === "error") {
      setError(message.message);
      return;
    }
    if (message.type === "tts-position") {
      if (waitingForPosition.current) setTtsPosition(message);
      waitingForPosition.current = false;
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
        const entry = added.entry;
        send({ type: "paint", highlight: toViewer(entry, next.notes.some((note) => note.id === entry.id)) });
        openHighlight(added.entry.id, message.anchor);
      }
      return;
    }
    if (message.type === "open-highlight") {
      if (shelfRef.current.highlights.some((highlight) => highlight.id === message.id)) {
        if (activeId === message.id) dismissSheet();
        else openHighlight(message.id, message.anchor);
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
      if (updated) send({ type: "paint", highlight: toViewer(updated, shelfRef.current.notes.some((n) => n.id === updated.id)) });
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
    if (updated) send({ type: "paint", highlight: toViewer(updated, shelfRef.current.notes.some((n) => n.id === updated.id)) });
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
    send({ type: "paint", highlight: toViewer(snapshot.highlight, !!snapshot.note) });
  }

  const pageLabel =
    book.format === "pdf" && location.page
      ? location.pageCount
        ? `p. ${location.page} of ${location.pageCount}`
        : `p. ${location.page}`
      : location.section ||
        (book.format === "epub" ? "EPUB" : book.format === "markdown" ? "Markdown" : book.format.toUpperCase());

  const fraction = location.page && location.pageCount && location.pageCount > 1
    ? (location.page - 1) / (location.pageCount - 1) : location.scrollFraction;
  const progressMark = fraction === undefined ? null : Math.round(Math.min(1, Math.max(0, fraction)) * 8);
  const currentRotation = location.page ? shelf.rotations?.[String(location.page)] ?? 0 : 0;

  return (
    <View style={[styles.reader, { backgroundColor: palette.canvas }]}>
      {chromeVisible ? (
        <View style={[styles.header, { backgroundColor: chromePaper, borderBottomColor: palette.line }]}>
          <Pressable
            testID="reader-library"
            accessibilityRole="button"
            accessibilityLabel={backLabel ?? "Library"}
            onPress={() => {
              leaveReader(onBack);
            }}
            style={[styles.back, wideHeader && styles.wideBack]}
          >
            <Icon name="back" size={26} color={palette.accent} />
          </Pressable>
          <Pressable testID="reader-tool-find" accessibilityRole="button" accessibilityLabel="Find in book"
            onPress={() => { openExclusiveModal({ kind: "none" }); setFindOpen((prev) => !prev); }} style={styles.back}>
            <Icon name="search" color={findOpen ? palette.accent : palette.ink} />
          </Pressable>
          <View style={styles.titleGroup}>
            <Text testID="reader-title" style={[styles.readerTitle, { color: palette.ink }]} numberOfLines={1}>
              {book.title}
            </Text>
            <View style={styles.folio}>
              {progressMark !== null && width / fontScale >= 350 ? (
                <View style={styles.ticks} accessible={false} importantForAccessibility="no-hide-descendants">
                  {Array.from({ length: 9 }, (_, index) => (
                    <View key={index} style={{
                      width: 2, height: progressMark === index ? 10 : 6, borderRadius: 1,
                      backgroundColor: index <= progressMark ? palette.accent : palette.line,
                    }} />
                  ))}
                </View>
              ) : null}
              <Text style={[styles.footerPosition, { color: palette.inkSecondary }]} numberOfLines={1} testID="reader-position">
                {pageLabel}
              </Text>
            </View>
          </View>
          <Pressable testID="reader-tool-bookmark" accessibilityRole="button"
            accessibilityLabel={isBookmarked ? "Remove bookmark" : "Bookmark page"}
            accessibilityState={{ selected: isBookmarked }} onPress={handleToggleBookmark} style={styles.back}>
            <Icon name="bookmark" filled={isBookmarked} color={isBookmarked ? palette.accent : palette.ink} />
          </Pressable>
          <Pressable testID="reader-notebook" accessibilityRole="button" accessibilityLabel="Notebook"
            onPress={() => leaveReader(onOpenNotebook)} style={styles.back}>
            {wideHeader ? (
              <Text style={[styles.notebook, { color: palette.accent }]}>Notebook</Text>
            ) : <Icon name="notebook" color={palette.accent} />}
          </Pressable>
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

      <View testID="reader-canvas" style={[styles.surface, { backgroundColor }]}>
        {settingsReady && uri && base64 && (book.format !== "pdf" || workerSource) ? (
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

        <PassageCard
          ref={card}
          paper={backgroundColor}
          kind={modal.kind === "lookup" ? "word" : modal.kind === "tutor" ? "tutor" : modal.kind === "page-note" ? "page" : "note"}
        >
          {active ? (
            <HighlightCard
              key={active.id}
              paper={backgroundColor}
              highlight={active}
              note={activeNote}
              draft={draft}
              onDraft={setDraft}
              onColor={chooseColor}
              onSave={saveDraft}
              onRemove={removeActive}
              onClose={dismissSheet}
              onLookup={() => void startWordLookup({
                ...active, sentence: lookupSentence(active.prefix, active.quote, active.suffix),
              })}
              onShare={() => void Share.share({ message: "“" + active.quote + "” — " + book.title })}
              onAsk={() => openExclusiveModal({ kind: "tutor", from: "note" })}
            />
          ) : modal.kind === "lookup" && lookupState ? (
            <LookupSheet
              paper={backgroundColor}
              canPronounce={ttsPosition === null}
              state={lookupState}
              onRefresh={() => {
                if (lookupSourceRef.current) void startWordLookup(lookupSourceRef.current, true);
              }}
              onUndoSave={undoLookupSave}
              onToggleLearned={toggleLookupLearned}
              onAsk={() => openExclusiveModal({ kind: "tutor", from: "word" })}
              onClose={closeModal}
            />
          ) : modal.kind === "tutor" && passage ? (
            <TutorCard
              key={passage.id}
              quote={passage.quote}
              context={[passage.prefix, passage.quote, passage.suffix].join("").trim()}
              bookTitle={book.title}
              locationLabel={passage.page ? "p. " + passage.page : passage.section || pageLabel}
              paper={backgroundColor}
              word={modal.from === "word" ? lookupState?.word : undefined}
              onSave={keepTutorAnswer}
              onClose={closeModal}
            />
          ) : modal.kind === "page-note" ? (
            <PageNoteSheet
              paper={backgroundColor}
              locationLabel={modal.label}
              onSave={saveStandalonePageNote}
              onClose={closeModal}
            />
          ) : null}
        </PassageCard>

        {modal.kind === "navigation" || modal.kind === "appearance" ? (
          <Pressable
            testID={modal.kind === "navigation" ? "nav-sheet-backdrop" : "appearance-sheet-backdrop"}
            accessibilityRole="button"
            accessibilityLabel={modal.kind === "navigation" ? "Dismiss navigation" : "Dismiss appearance settings"}
            style={[StyleSheet.absoluteFill, { zIndex: 24, backgroundColor: palette.backdrop }]}
            onPress={closeModal}
          />
        ) : null}
        <Slide open={modal.kind === "navigation"} edge="left" style={[styles.drawer, { left: 0 }]}>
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
              onClose={closeModal}
            />
          ) : null}
        </Slide>

        <Slide open={modal.kind === "appearance"} edge="right" style={[styles.drawer, { right: 0 }]}>
          {modal.kind === "appearance" ? (
            <AppearanceSheet
              format={book.format}
              appearance={settings.appearance}
              currentRotation={currentRotation}
              onChange={updateAppearance}
              onRotatePdf={book.format === "pdf" ? rotateCurrentPdfPage : undefined}
              onClose={closeModal}
            />
          ) : null}
        </Slide>
      </View>

      {pacerOpen ? (
        <PacerBar
          prefs={pacerPrefs}
          runtime={pacerRuntime}
          bottomInset={insets.bottom}
          onTogglePlay={togglePacerPlay}
          onStepSentence={(delta) => send({ type: "pacer-step", delta })}
          onChangeWpm={(wpm) => updatePacerPrefs({ ...pacerPrefs, wpm })}
          onToggleSpotlight={() => updatePacerPrefs({ ...pacerPrefs, spotlight: !pacerPrefs.spotlight })}
          onToggleRamp={() => updatePacerPrefs({ ...pacerPrefs, rampEnabled: !pacerPrefs.rampEnabled })}
          onClose={togglePacer}
        />
      ) : null}
      {ttsPosition ? (
        <View style={{ paddingBottom: Math.max(insets.bottom, 6), backgroundColor: palette.playerSurface }}>
          <Narration
            slices={slices}
            position={ttsPosition}
            rate={settings.ttsRate}
            follow={settings.ttsFollowAlong}
            onRate={(ttsRate) => updateSpeech({ ttsRate })}
            onFollow={() => updateSpeech({ ttsFollowAlong: !settings.ttsFollowAlong })}
            onClose={() => setTtsPosition(null)}
            send={send}
          />
        </View>
      ) : null}
      {chromeVisible && !pacerOpen && !ttsPosition ? (
        <View
          testID="reader-bottom-bar"
          style={[
            styles.bottomBar,
            {
              backgroundColor: chromePaper,
              borderTopColor: palette.line,
              paddingBottom: Math.max(insets.bottom, 6),
            },
          ]}
        >
          {history.back.length || history.forward.length || status.state !== "unpaired" ? (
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
              {status.state !== "unpaired" ? <SyncStatusChip status={status} /> : null}
            </View>
          ) : null}

          <View style={styles.toolbarRow}>
            <Pressable
              testID="reader-tool-contents"
              accessibilityRole="button"
              accessibilityLabel="Contents, bookmarks and marks"
              onPress={() => openExclusiveModal({ kind: "navigation", tab: "contents" })}
              style={styles.toolBtn}
            >
              <Icon name="contents" color={palette.ink} />
              <Text style={[styles.toolLabel, { color: palette.inkSecondary }]}>Contents</Text>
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

            {book.format !== "html" ? (
              <Pressable testID="reader-pacer-toggle" accessibilityRole="button" accessibilityLabel="Open Silent Pacer"
                disabled={!canPace} onPress={togglePacer} style={[styles.toolBtn, !canPace && styles.dimmed]}>
                <Icon name="pace" color={palette.ink} />
                <Text style={[styles.toolLabel, { color: palette.inkSecondary }]}>Pace</Text>
              </Pressable>
            ) : null}
            <Pressable testID="reader-tool-tts" accessibilityRole="button" accessibilityLabel="Read Aloud"
              disabled={articleUnavailable} onPress={startNarration} style={[styles.toolBtn, articleUnavailable && styles.dimmed]}>
              <Icon name="listen" color={palette.accent} />
              <Text style={[styles.toolLabel, { color: palette.accent }]}>Listen</Text>
            </Pressable>

            <Pressable
              testID="reader-tool-page-note"
              accessibilityRole="button"
              accessibilityLabel="Add page note"
              onPress={() => openExclusiveModal({
                kind: "page-note", label: pageLabel, page: location.page,
                cfi: location.cfi ?? location.anchor, section: location.section,
              })}
              style={styles.toolBtn}
            >
              <Icon name="note" color={palette.ink} />
              <Text style={[styles.toolLabel, { color: palette.inkSecondary }]}>Note</Text>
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
    paddingHorizontal: 6,
    paddingVertical: 6,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  back: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, justifyContent: "center", alignItems: "center" },
  wideBack: { width: 68, alignItems: "flex-start", paddingLeft: 12 },
  titleGroup: { flex: 1, alignItems: "center", gap: 2 },
  readerTitle: { fontFamily: serif, fontSize: 17, fontStyle: "italic", maxWidth: "100%" },
  notebook: { fontSize: 14, fontWeight: "600", paddingRight: 5 },
  folio: { flexDirection: "row", alignItems: "center", gap: 7, maxWidth: "100%" },
  ticks: { flexDirection: "row", alignItems: "center", gap: 3 },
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
    fontFamily: serif,
    fontStyle: "italic",
    position: "absolute",
    alignSelf: "center",
    fontSize: 12,
    fontVariant: ["tabular-nums"],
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
  drawer: { position: "absolute", zIndex: 25, top: 0, bottom: 0, width: "92%", maxWidth: 460 },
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
  historyBtn: { minHeight: 44, justifyContent: "center" },
  historyLabel: { fontSize: 12, fontWeight: "600" },
  dimmed: { opacity: 0.4 },
  footerPosition: { flexShrink: 1, fontSize: 12, fontVariant: ["tabular-nums"] },
  toolbarRow: {
    flexWrap: "wrap",
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
  },
  toolBtn: {
    flex: 1,
    minHeight: tokens.touchTarget,
    alignItems: "center",
    justifyContent: "center",
    gap: 4,
    paddingVertical: 5,
    minWidth: tokens.touchTarget,
  },
  toolGlyph: { fontSize: 20, fontFamily: serif },
  toolLabel: { fontSize: 12, fontWeight: "500" },
});
