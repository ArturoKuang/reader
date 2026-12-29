import { useCallback, useEffect, useMemo, useRef, useState, type ComponentType, type Ref } from "react";
import AsyncStorage from "@react-native-async-storage/async-storage";
import {
  ActivityIndicator,
  AppState,
  Keyboard,
  KeyboardAvoidingView,
  Linking,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import WebView, { type WebViewMessageEvent, type WebViewProps } from "react-native-webview";
import type { MarkRecord, NoteRecord, ReadingLocator, TocItem } from "../contract/types";
import { autoReanchorOnOpen, persistReanchoredHighlight } from "../highlight/store";
import { parseViewerMessage } from "../reader/bridge";
import { recordViewerPerfMark } from "../reader/perfMarks";
import { parseTestSelectUrl, type TestSelectRequest } from "../reader/testSelect";
import { isTestSelectEnabled } from "../shared/devFlags";
import type { HostToViewer, ViewerLocationMessage, ViewerPlaceMessage } from "../reader/bridge";
import { coverUri, saveBookText, saveCover } from "../reader/bookText";
import { changedMarks, viewerMarks } from "../reader/viewerMarks";
import { File } from "expo-file-system";
import { viewerRoot } from "../reader/installViewer";
import { emptyShelf, serializeShelf } from "../shared/shelf";
import { queueShelfWrite, readShelf } from "../reader/shelfWrites";
import type { BookShelf } from "../shared/shelf";
import { makeId } from "../reader/ids";
import { parseProgress, progressKey, progressRatio, serializeProgress, type BookProgress } from "../library/progress";
import type { LibraryBook } from "../library/catalog";
import { strFromU8 } from "fflate";
import { parseMarkdown, renderMarkdownArticle } from "../markdown";
import { epubChapterKey, markdownSectionKey, type LocalShelfPatch } from "../sync/engine";
import { canonicalJson } from "../sync/canonical";
import { useEchoes } from "./hooks/useEchoes";
import { usePassageHelp } from "./hooks/usePassageHelp";
import { useSync } from "./sync/SyncProvider";
import { SyncStatusChip } from "./sync/SyncStatusChip";
import { unpairedStatus } from "../sync/controller";
import type { Locator, RegisterBookRequest } from "../sync/wire";
import { useAppDark, useTheme } from "./ThemeContext";
import { useAppSettings } from "./AppSettingsProvider";
import { floatingBottom, homeKind } from "./homeLayout";
import { typeRamp } from "./Paper";
import { SheetStage } from "./PaperSheet";
import { pageTheme } from "../shared/readingThemes";
import { findLine, leadOf, readingLine, type TextPlace } from "../shared/bookText";
import { headingAt } from "../shared/toc";
import { passageLocator, type JumpTo } from "../shared/navigation";
import { reconnected } from "../shared/noteText";
import { earlierNotes, type EarlierNote } from "../shared/relatedNotes";
import { applyResume as planResume, priorLocator, type PositionToastView } from "./resumeOffer";
import type { ReadingAppearance } from "../shared/settings";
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
import { epubChapterIndex, type TextSlice } from "../highlight/locate";
import { Floating, Pill, PlaceLabel, ReaderBar, ReaderDock, TopFade, type ReaderActions } from "./reader/ReaderChrome";
import { useChrome } from "./reader/useChrome";
import { BookNotesSheet } from "./reader/BookNotesSheet";
import { ConnectSheet } from "./reader/ConnectSheet";
import { ContentsSheet } from "./reader/ContentsSheet";
import { FindBar } from "./reader/FindBar";
import { AppearanceSheet } from "./reader/AppearanceSheet";
import { Narration, type NarrationPosition } from "./reader/Narration";
import { NotePeek } from "./reader/NotePeek";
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

/** How long an Undo stays up. */
export const UNDO_MS = 8000;
/** How long the way back stays up after a jump. */
const WAY_BACK_MS = 12_000;

/** What the controls take of the page before its first line. A turned page has room for them only on an iPad. */
const CONTROLS = homeKind === "ipad" ? 62 : homeKind === "android" ? 54 : 44;

type ActiveModal =
  | { kind: "none" }
  | { kind: "contents" }
  | { kind: "appearance" }
  | { kind: "notes" }
  | { kind: "peek"; note: EarlierNote }
  | { kind: "connect"; id: string }
  | { kind: "page-note"; label: string; page?: number; cfi?: string; section?: string };

/** One thing to do about what just happened. */
interface Offer {
  kind: "undo" | "resume" | "back";
  says?: string;
  action: string;
  run: () => void;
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
  onAllNotes,
  onJumpGlobalMark,
  onOpenNote,
  cameFrom,
  problem,
  onOpenSettings,
  loadNotes,
  jumpTo,
}: {
  book: LibraryBook;
  backLabel?: string;
  loadBase64: () => Promise<string>;
  onBack: () => void;
  onOpenNotebook: () => void;
  /** The notes of every book. */
  onAllNotes?: () => void;
  /** The other book a note led here from. */
  cameFrom?: string;
  /** Why another book did not open. */
  problem?: string | null;
  onJumpGlobalMark?: (mark: MarkRecord) => void;
  /** Follows a related note into another book. */
  onOpenNote?: (fingerprint: string, jumpTo: JumpTo) => void;
  onOpenSettings?: () => void;
  /** The notes and kept words of every book. */
  loadNotes?: (openBook: string) => Promise<EarlierNote[]>;
  jumpTo?: JumpTo;
}) {
  const controller = useSync();
  const sync = book.format === "html" ? null : controller;
  const isArticle = book.format === "markdown" || book.format === "html";
  const { palette } = useTheme();
  const appDark = useAppDark();
  const syncRef = useRef(sync);
  const insets = useSafeAreaInsets();
  const webRef = useRef<ReaderWebHandle>(null);
  const shelfRef = useRef<BookShelf>(emptyShelf());
  const bookBytesRef = useRef(book.size);
  const jumpRef = useRef(jumpTo);
  const progressRef = useRef<BookProgress | null>(null);
  /** The place other devices were last told about. Its line is known a moment later. */
  const syncedLocatorRef = useRef<Locator | null>(null);
  const lineBeforeRef = useRef<string | undefined>(undefined);
  /** The top of the page that another device's place opened at, until the reader moves on from there. */
  const landingRef = useRef<{ line?: string } | null>(null);
  const openedRef = useRef(false);
  const resumeSettledRef = useRef(false);
  const pendingLocation = useRef<ViewerLocationMessage | null>(null);
  const pendingPlace = useRef<ViewerPlaceMessage | null>(null);
  const corpusReadyRef = useRef(false);
  const pendingTestSelectRef = useRef<TestSelectRequest | null>(null);
  const loadBase64Ref = useRef(loadBase64);
  const offerTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const viewerReady = useRef(false);
  const loadedRef = useRef(false);
  const backLocatorRef = useRef<Locator | null>(null);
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
  const [offer, setOffer] = useState<Offer | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [renderedBook, setRenderedBook] = useState<string | null>(null);
  const [location, setLocation] = useState<{
    page?: number;
    pageCount?: number;
    section?: string;
    cfi?: string;
    anchor?: string;
    scrollFraction?: number;
  }>({});
  const [toc, setToc] = useState<TocItem[]>([]);
  const [globalMarks, setGlobalMarks] = useState<MarkRecord[]>([]);
  const [history, setHistory] = useState<NavigationHistory>(emptyHistory);
  const { settings, ready: settingsReady, updateSettings } = useAppSettings();
  const theme = pageTheme(settings.appearance.theme, appDark);
  const backgroundColor = !settingsReady ? palette.canvas : book.format === "pdf" ? theme.canvas : theme.background;
  const appearance = useMemo<ReadingAppearance>(() => ({ ...settings.appearance, theme: theme.id }), [settings.appearance, theme.id]);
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
    showChrome(false);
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
  const { shown: chromeShown, show: showChrome } = useChrome({
    ready: renderedBook === book.fingerprint, busy: modal.kind !== "none" || findOpen,
  });

  // Read Aloud (TTS) state
  const [slices, setSlices] = useState<TextSlice[]>([]);
  const slicesRef = useRef<TextSlice[]>([]);
  const articleUnavailable = useMemo(
    () => isArticle && !slices.some((slice) => /\S/.test(slice.text)),
    [isArticle, slices],
  );
  const canPace = slices.length > 0 && !articleUnavailable;
  const [ttsPosition, setTtsPosition] = useState<NarrationPosition | null>(null);
  const waitingForPosition = useRef(false);
  const status = sync?.status ?? unpairedStatus;
  const showSyncWarning = !["unpaired", "synced", "syncing"].includes(status.state);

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

  function gotoReadingLocator(target: ReadingLocator, action: "jump" | "follow" | "return" = "jump") {
    if (action === "follow") leavePlace();
    if (target.format === "pdf") send({ type: "goto", page: target.page });
    else if (target.format === "epub") send({ type: "goto", cfi: target.cfi });
    else send({
      type: "goto", anchor: target.anchor, progression: target.progression,
      restoreScroll: action === "return" || undefined,
    });
  }

  /** Remembers this place before going to another one in the book, and offers the way back to it. */
  function leavePlace() {
    const from = currentReadingLocator();
    if (!from) return;
    setHistory((prev) => recordJump(prev, from));
    showChrome(false);
    makeOffer({
      kind: "back", action: "Back to where you were",
      run: () => {
        const here = currentReadingLocator();
        gotoReadingLocator(from, "return");
        setHistory((prev) => stepBack(prev, here).history);
      },
    }, WAY_BACK_MS);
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
      // Deleting a highlight takes the note that shares its id along.
      if (!nextNotes.has(id) && (nextHighlights.has(id) || !prevHighlights.has(id))) deleteNotes.push(id);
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
    const { painted, removed } = changedMarks(previous, next);
    for (const highlight of painted) send({ type: "paint", highlight });
    for (const id of removed) send({ type: "remove", id });
    const controller = syncRef.current;
    const change = options?.skipSync || !controller ? null : shelfChange(previous, next);
    const enginePromise = change
      ? controller!.applyLocalShelf(book.fingerprint, change.book, change.patch)
      : undefined;
    return queueShelfWrite(book.fingerprint, serializeShelf(next), enginePromise);
  }

  async function persistProgress(update: Omit<BookProgress, "updatedAt">, locator?: Locator) {
    // The remembered line belongs to the place it was read at.
    const next = { ...progressRef.current, line: undefined, section: undefined, ...update, updatedAt: nowMs() };
    progressRef.current = next;
    if (locator) syncedLocatorRef.current = locator;
    if (!next.line) lineBeforeRef.current = undefined;
    const at = syncedLocatorRef.current;
    const landing = landingRef.current;
    if (landing) {
      // That device knows its line. This page only starts somewhere before it.
      landing.line ??= next.line;
      if (next.line && next.line !== landing.line) landingRef.current = null;
    }
    const moved = !landingRef.current;
    await AsyncStorage.setItem(progressKey(book.fingerprint), serializeProgress(next));
    if (at && moved) syncRef.current?.updatePosition(book.fingerprint, at, {
        line: next.line, before: lineBeforeRef.current, section: next.section, fraction: progressRatio(next) ?? undefined,
      });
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
        syncedLocatorRef.current = null;
        landingRef.current = null;
        openedRef.current = false;
        resumeSettledRef.current = false;
        pendingLocation.current = null;
        pendingPlace.current = null;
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
    const payload = JSON.stringify({ type: "restore", highlights: viewerMarks(merged) });
    webRef.current?.injectJavaScript(`window.__hostMessage(${JSON.stringify(payload)}); true;`);
  }, [book.fingerprint, sync, sync?.isPaired, sync?.status.lastSyncedAt, uri]);

  const everyNote = useCallback(async () => {
    const others = await loadNotes?.(book.fingerprint) ?? [];
    return [...earlierNotes(shelfRef.current, book), ...others.filter((note) => note.book !== book.fingerprint)];
  }, [book, loadNotes]);

  const { help, helpOpen, openSaved } = usePassageHelp({
    book, shelfRef, slices, syncRef, commit, send, everyNote,
    notify: setNotice,
    offerUndo,
    onOpen: () => {
      setModal({ kind: "none" });
      setNotice(null);
      showChrome(false);
      if (pacerRuntime.playing) send({ type: "pacer-pause" });
    },
    onListen: ({ page, spineIndex, markdownSection, offset = 0 }) => {
      setModal({ kind: "none" });
      showChrome(false);
      setTtsPosition({ page, spineIndex, markdownSection, offset });
    },
    onPeek: (note) => setModal({ kind: "peek", note }),
    onConnect: (id) => setModal({ kind: "connect", id }),
    onSettings: () => onOpenSettings?.(),
    onBack: modal.kind === "none" ? onBack : closeModal,
  });
  const echoed = useEchoes({
    here: book.fingerprint, slices, notes: shelf.notes, everyNote, hidden: helpOpen || ttsPosition !== null, send,
  });

  useEffect(() => {
    if (!notice) return;
    const timeout = setTimeout(() => setNotice(null), 3200);
    return () => clearTimeout(timeout);
  }, [notice]);

  useEffect(() => {
    return () => {
      if (offerTimer.current) clearTimeout(offerTimer.current);
    };
  }, []);

  // The viewer gets both when it is ready, and again when they change.
  const { top, bottom } = insets;
  const start = book.format === "epub" && homeKind !== "ipad" ? 0 : CONTROLS;
  useEffect(() => {
    if (viewerReady.current) send({ type: "set-appearance", appearance });
  }, [appearance, send]);
  useEffect(() => {
    if (viewerReady.current) send({ type: "set-room", top, bottom, start });
  }, [bottom, send, start, top]);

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

  function closeModal() {
    Keyboard.dismiss();
    setModal({ kind: "none" });
  }

  function openExclusiveModal(next: ActiveModal) {
    Keyboard.dismiss();
    help.close();
    setModal(next);
  }

  /** Unfinished words in the card are kept before the book closes. */
  function leaveReader(go: () => void) {
    help.close();
    go();
  }

  function dropOffer() {
    if (offerTimer.current) clearTimeout(offerTimer.current);
    setOffer(null);
  }

  function makeOffer(next: Offer, stays: number) {
    if (next.kind === "back" && offer?.kind === "undo") return; // The history has the way back too.
    if (offerTimer.current) clearTimeout(offerTimer.current);
    setOffer(next);
    offerTimer.current = setTimeout(() => setOffer(null), stays);
  }

  function offerUndo(says: string, run: () => void) {
    setNotice(null);
    makeOffer({ kind: "undo", says, action: "Undo", run }, UNDO_MS);
  }

  /** Goes to an earlier note's own line, in this book or another. */
  function followNote(note: EarlierNote) {
    closeModal();
    help.close();
    if (note.book !== book.fingerprint) return onOpenNote?.(note.book, { highlightId: note.mark });
    const locator = passageLocator(book.format, note.page, note.cfi);
    if (!locator) return;
    gotoReadingLocator(locator, "follow");
    send({ type: "glow", id: note.mark });
  }

  /** Opens what the reader wrote in this book, on its own line. */
  function openOwnNote(note: EarlierNote) {
    closeModal();
    const locator = passageLocator(book.format, note.page, note.cfi);
    if (locator) gotoReadingLocator(locator, "follow");
    if (note.quote) openSaved(note.mark);
  }

  function toggleConnection(id: string, other: EarlierNote): boolean {
    const notes = reconnected(shelfRef.current.notes, { id, book: book.fingerprint }, other, new Date().toISOString());
    if (!notes) return false;
    void commit({ ...shelfRef.current, notes });
    help.connectionsChanged();
    return true;
  }

  function openMark(id: string) {
    const note = echoed(id);
    if (!note) openSaved(id);
    else if (ttsPosition) showChrome((shown) => !shown); // The mark is hidden while listening.
    else openExclusiveModal({ kind: "peek", note });
  }

  /** The page opened where another device left off. */
  function offerPrior({ lead, action, locator: prior, durationMs }: PositionToastView) {
    makeOffer({
      kind: "resume", says: lead, action,
      run: () => {
        if (!prior) return;
        landingRef.current = null;
        backLocatorRef.current = prior;
        gotoReadingLocator(prior, "return");
        if (prior.format === "pdf") {
          setLocation((current) => ({ ...current, page: prior.page }));
          void persistProgress({ page: prior.page }, prior);
        } else if (prior.format === "epub") {
          setLocation((current) => ({ ...current, cfi: prior.cfi }));
          void persistProgress({ chapterKey: epubChapterKey(prior.cfi), cfi: prior.cfi, progression: prior.progression }, prior);
        } else {
          const anchor = markdownSectionKey(prior.anchor);
          setLocation((current) => ({ ...current, anchor }));
          void persistProgress({ anchor, progression: prior.progression }, { format: "markdown", anchor, progression: prior.progression });
        }
      },
    }, durationMs);
  }

  function flashNotice(text: string) {
    setNotice(text);
  }

  function applyJump(target: JumpTo | undefined) {
    if (!target) return;
    if (target.line) return send({ type: "reveal", ...target.line });
    const { highlights, notes, words = [] } = shelfRef.current;
    const saved = target.highlightId
      ? [...highlights, ...notes, ...words.flatMap((word) => word.lookups)].find((item) => item.id === target.highlightId) : undefined;
    const locator = (saved && passageLocator(book.format, saved.page, saved.cfi)) ?? target.locator;
    if (locator) gotoReadingLocator(locator);
    if (target.highlightId && target.sourceOnly) {
      // Point out the line without giving away the answer. Keep Back in
      // reach until the reader moves on or taps to hide the controls.
      showChrome(true);
      if (saved) send({ type: "glow", id: saved.id });
    } else if (saved) openSaved(saved.id);
  }

  /** The line another device stopped at, in the text of the page or chapter it named. */
  function placeOfLine(near: Locator, line: string, before?: string): TextPlace | null {
    for (const { page, spineIndex, markdownSection, text } of slicesRef.current) {
      if (near.format === "pdf" ? page !== near.page : near.format === "epub" && spineIndex !== epubChapterIndex(near.cfi)) continue;
      const found = findLine(text, line, before);
      if (found) return { page, spineIndex, markdownSection, ...found };
    }
    return null;
  }

  async function applyResume() {
    if (openedRef.current) return;
    openedRef.current = true;
    const target = jumpRef.current;
    if (target) {
      resumeSettledRef.current = true;
      applyJump(target);
      return;
    }
    // A web page stays on this phone, and its viewer opened it at its place.
    if (book.format === "html") {
      resumeSettledRef.current = true;
      return;
    }
    const controller = syncRef.current;
    const saved = progressRef.current;
    const prior = priorLocator(book.format, saved);
    const here = { page: saved?.page, chapterKey: saved?.chapterKey, anchor: saved?.anchor, line: saved?.line, readAt: saved?.updatedAt };
    const offer = controller ? await controller.openBook(book.fingerprint, here) : null;
    if (!loadedRef.current) return;
    const planned = planResume(offer, prior);
    const waiting = pendingLocation.current;
    const place = pendingPlace.current;
    pendingLocation.current = null;
    pendingPlace.current = null;
    resumeSettledRef.current = true;
    if (planned.jump) {
      backLocatorRef.current = planned.jump;
      if (offer?.line) landingRef.current = {};
      const line = offer?.line ? placeOfLine(planned.jump, offer.line, offer.before) : null;
      if (line) send({ type: "reveal", ...line });
      else gotoReadingLocator(planned.jump, offer?.locator ? "jump" : "return");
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
    if (place && !planned.jump) receivePlace(place);
    if (planned.toast) offerPrior(planned.toast);
  }

  function updateAppearance(next: ReadingAppearance) {
    updateSettings({ ...settings, appearance: next });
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
    openExclusiveModal({ kind: "none" });
    showChrome(false);
    if (!isArticle) {
      setTtsPosition(location);
      return;
    }
    waitingForPosition.current = true;
    send({ type: "tts-position" });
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
    flashNotice("Kept your page note");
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
    leavePlace();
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
    if (offer?.kind === "back") dropOffer();
    setHistory(stepped.history);
    gotoReadingLocator(stepped.target, "return");
  }

  function handleStepForward() {
    const stepped = stepForward(history, currentReadingLocator());
    if (!stepped.target) return;
    setHistory(stepped.history);
    gotoReadingLocator(stepped.target, "return");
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

  /** The library shows the line the reader stopped at, and the chapter it is in. */
  function receivePlace({ page, spineIndex, markdownSection, offset }: ViewerPlaceMessage) {
    if (backLocatorRef.current) return;
    const slice = slicesRef.current.find((item) =>
      item.page === page && item.spineIndex === spineIndex && item.markdownSection === markdownSection);
    const line = slice && readingLine(slice, offset);
    if (!line) return;
    const section = page === undefined ? lastLocationRef.current.section : headingAt(toc, { page })?.label;
    lineBeforeRef.current = leadOf(slice, line);
    void persistProgress({ line: line.text, section });
  }

  function onViewerMessage(raw: string) {
    const message = parseViewerMessage(raw);
    if (!message) return;
    if (message.type === "ready") {
      if (!base64) return;
      viewerReady.current = true;
      send({ type: "set-room", top, bottom, start });
      send({ type: "set-appearance", appearance });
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
      if (modal.kind === "none" && !findOpen) showChrome((shown) => !shown);
      return;
    }
    if (message.type === "moved") {
      showChrome(false);
      return;
    }
    if (message.type === "perf") {
      setRenderedBook(book.fingerprint);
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
      setRenderedBook(book.fingerprint);
      if (cameFrom && !corpusReadyRef.current) {
        makeOffer({ kind: "back", action: `Back to ${cameFrom}`, run: () => leaveReader(onBack) }, WAY_BACK_MS);
      }
      corpusReadyRef.current = true;
      const text = message.slices.map(({ playbackText: lines, ...slice }) => (
        lines ? { ...slice, text: lines.replace(/\n/g, " "), lines } : slice
      ));
      slicesRef.current = text;
      setSlices(text);
      // Search and the shelf do without them if the phone is out of room.
      saveBookText(book.sha256, text).catch(() => {});
      if (!isArticle && !coverUri(book.sha256)) send({ type: "cover" });
      const current = shelfRef.current;
      const restored = autoReanchorOnOpen(current.highlights, current.notes, message.slices);
      const next =
        restored.reanchoredIds.length > 0
          ? { ...current, highlights: restored.highlights, notes: restored.notes }
          : current;
      // SYNC_SPEC §3.2: automatic re-anchors on open stay local until the user edits the record.
      if (restored.reanchoredIds.length > 0) void commit(next, { skipSync: true });
      send({ type: "restore", highlights: viewerMarks(next) });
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
    if (message.type === "place") {
      if (resumeSettledRef.current) receivePlace(message);
      else pendingPlace.current = message;
      return;
    }
    if (message.type === "cover") {
      saveCover(book.sha256, message.jpeg).catch(() => {});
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
      const { type: _, ...passage } = message;
      if (passage.quote.trim()) help.select(passage);
      return;
    }
    if (message.type === "help-action") {
      help.act(message.id, message.act, message.value);
      return;
    }
    if (message.type === "help-draft") {
      help.draft(message.id, message.question, message.words);
      return;
    }
    if (message.type === "open-highlight") {
      openMark(message.id);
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
      if (message.reason !== "restore") {
        setNotice(book.format === "pdf" ? `Re-anchored on page ${updated?.page ?? "?"}` : "Re-anchored by quote");
      }
    }
  }

  const progress = location.scrollFraction === undefined ? "" : `${Math.round(location.scrollFraction * 100)}%`;
  const pageLabel =
    book.format === "pdf" && location.page
      ? location.pageCount
        ? `p. ${location.page} of ${location.pageCount}`
        : `p. ${location.page}`
      : location.section || progress || "Start";

  const currentRotation = location.page ? shelf.rotations?.[String(location.page)] ?? 0 : 0;

  function sheet() {
    if (modal.kind === "contents") {
      return (
        <ContentsSheet
          format={book.format}
          page={location.page}
          pageCount={location.pageCount}
          toc={toc}
          here={headingAt(toc, location)?.id}
          bookmarks={currentBookmarks}
          localMarks={currentLocalMarks}
          globalMarks={globalMarks}
          bookmarked={isBookmarked}
          onFind={() => {
            closeModal();
            showChrome(false);
            setFindOpen(true);
          }}
          onJumpToc={(item) => {
            leavePlace();
            if (typeof item.page === "number") send({ type: "goto", page: item.page });
            else if (item.cfi) send({ type: "goto", cfi: item.cfi });
            else if (item.href) send({ type: "goto", href: item.href });
            else if (item.anchorId) send({ type: "goto", anchorId: item.anchorId });
          }}
          onJumpPage={(pageNum) => {
            leavePlace();
            send({ type: "goto", page: pageNum });
          }}
          onToggleBookmark={handleToggleBookmark}
          onJumpBookmark={(bm) => {
            leavePlace();
            if (typeof bm.page === "number") send({ type: "goto", page: bm.page });
            else if (bm.cfi) send({ type: "goto", cfi: bm.cfi });
            else if (bm.anchor) send({ type: "goto", anchor: bm.anchor, progression: bm.scrollFraction });
            else if (typeof bm.scrollFraction === "number") send({ type: "goto", scrollFraction: bm.scrollFraction });
          }}
          onDeleteBookmark={handleDeleteBookmark}
          onSetMark={handleSetMark}
          onJumpMark={handleJumpMark}
          onDeleteMark={handleDeleteMark}
          onStepBack={history.back.length ? handleStepBack : undefined}
          onStepForward={history.forward.length ? handleStepForward : undefined}
          onClose={closeModal}
        />
      );
    }
    if (modal.kind === "appearance") {
      return (
        <AppearanceSheet
          format={book.format}
          appearance={settings.appearance}
          currentRotation={currentRotation}
          onChange={updateAppearance}
          onRotatePdf={book.format === "pdf" ? rotateCurrentPdfPage : undefined}
          onPace={canPace && !pacerOpen && book.format !== "html" ? togglePacer : undefined}
          onClose={closeModal}
        />
      );
    }
    if (modal.kind === "notes") {
      return (
        <BookNotesSheet
          notes={earlierNotes(shelf, book)}
          onOpen={openOwnNote}
          onWrite={() => openExclusiveModal({
            kind: "page-note", label: pageLabel, page: location.page, cfi: location.cfi ?? location.anchor, section: location.section,
          })}
          onNotebook={() => leaveReader(onOpenNotebook)}
          onAllNotes={onAllNotes && (() => leaveReader(onAllNotes))}
          onClose={closeModal}
        />
      );
    }
    if (modal.kind === "page-note") return <PageNoteSheet locationLabel={modal.label} onSave={saveStandalonePageNote} onClose={closeModal} />;
    if (modal.kind === "peek") return <NotePeek note={modal.note} book={book.fingerprint} everyNote={everyNote} onOpen={followNote} onClose={closeModal} />;
    if (modal.kind === "connect") {
      return <ConnectSheet id={modal.id} book={book.fingerprint} everyNote={everyNote} onToggle={(other) => toggleConnection(modal.id, other)} onClose={closeModal} />;
    }
    return null;
  }

  const listening = ttsPosition !== null;
  const place = chromeShown ? pageLabel : undefined;
  const actions: ReaderActions = {
    onContents: () => openExclusiveModal({ kind: "contents" }),
    onListen: articleUnavailable ? undefined : startNarration,
    onAppearance: () => openExclusiveModal({ kind: "appearance" }),
    onNotes: () => openExclusiveModal({ kind: "notes" }),
  };

  return (
    <View style={[styles.reader, { backgroundColor: palette.canvas }]}>
      {/* A sheet has the screen to itself for someone who listens to it. */}
      <View style={styles.reader} accessibilityElementsHidden={modal.kind !== "none"}
        importantForAccessibility={modal.kind === "none" ? "auto" : "no-hide-descendants"}>
        {/* Android draws the keyboard over the book, so what is being written needs the page to end above it. */}
        <KeyboardAvoidingView testID="reader-canvas" behavior="padding"
          enabled={Platform.OS === "android" && modal.kind === "none" && !findOpen}
          style={[styles.surface, { backgroundColor }]}>
          {settingsReady && uri && base64 && (book.format !== "pdf" || workerSource) ? (
            <ReaderWeb
              testID="reader-surface"
              style={styles.web}
              originWhitelist={["*"]}
              source={{ uri }}
              allowFileAccess
              allowFileAccessFromFileURLs
              allowUniversalAccessFromFileURLs
              keyboardDisplayRequiresUserAction={false}
              hideKeyboardAccessoryView
              allowingReadAccessToURL={uri.slice(0, uri.lastIndexOf("/") + 1)}
              onError={(event) => setError(event.nativeEvent.description || "Unable to open this book.")}
              onMessage={(event: WebViewMessageEvent) => onViewerMessage(event.nativeEvent.data)}
              ref={webRef}
            />
          ) : null}
          {!error && renderedBook !== book.fingerprint ? (
            <View pointerEvents="none" style={[StyleSheet.absoluteFill, styles.opening]}>
              <ActivityIndicator accessibilityLabel="Opening book" color={palette.muted} />
            </View>
          ) : null}
        </KeyboardAvoidingView>

        {/* Only the text of an article runs on under the way back. */}
        <TopFade shown={chromeShown && !findOpen && isArticle} color={backgroundColor} />
        <ReaderBar shown={chromeShown && !findOpen} title={book.title} backLabel={backLabel} onBack={() => leaveReader(onBack)} actions={actions} />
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

        {error || problem ? (
          <Text testID="reader-error" accessibilityLiveRegion="polite"
            style={[styles.error, { top: insets.top + 68, color: palette.statusError, backgroundColor: palette.sheet }]}>
            {error || problem}
          </Text>
        ) : null}
        {notice ? (
          <Text testID="reader-notice" accessibilityLiveRegion="polite"
            style={[styles.notice, { top: insets.top + (chromeShown && homeKind !== "iphone" ? 72 : 12), backgroundColor: palette.accent, color: palette.accentInk }]}>
            {notice}
          </Text>
        ) : null}

        {!chromeShown && !listening && !pacerOpen && !helpOpen && !findOpen ? (
          <Pressable testID="reader-show-controls" accessibilityRole="button" accessibilityLabel="Show the controls" onPress={() => showChrome(true)}
            style={[styles.margin, book.format === "epub" ? { height: insets.bottom + 42, paddingBottom: insets.bottom } : { height: Math.max(insets.bottom, 14) }]}>
            {book.format === "epub" ? <Text testID="reader-folio" numberOfLines={1} style={[typeRamp.meta, styles.numbers, { color: palette.muted }]}>{[location.section, progress].filter(Boolean).join(" · ")}</Text> : null}
          </Pressable>
        ) : null}

        <View pointerEvents="box-none" style={[styles.foot, homeKind === "android" ? null : { paddingBottom: floatingBottom(insets.bottom) }]}>
          {offer ? (
            <Pill testID={{ undo: "undo-toast", resume: "position-toast", back: "reader-way-back" }[offer.kind]} actionID={`${offer.kind}-action`}
              says={offer.says} action={offer.action} onPress={() => { dropOffer(); offer.run(); }} />
          ) : null}
          {listening ? (
            <Narration
              key={JSON.stringify(ttsPosition)}
              slices={slices}
              position={ttsPosition}
              held={helpOpen}
              rate={settings.ttsRate}
              follow={settings.ttsFollowAlong}
              place={place}
              bookmarked={isBookmarked}
              onRate={(ttsRate) => updateSettings({ ...settings, ttsRate })}
              onClose={() => setTtsPosition(null)}
              send={send}
            />
          ) : (
            <>
              <Floating shown={chromeShown && !findOpen} from={16} style={styles.status}>
                {showSyncWarning ? <SyncStatusChip status={status} /> : null}
                <PlaceLabel text={pageLabel} bookmarked={isBookmarked} />
              </Floating>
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
              ) : <ReaderDock shown={chromeShown && !findOpen} actions={actions} />}
            </>
          )}
        </View>
      </View>

      <SheetStage>{sheet()}</SheetStage>
    </View>
  );
}

type ReaderWebHandle = { injectJavaScript: (script: string) => void };

const ReaderWeb = WebView as unknown as ComponentType<WebViewProps & { ref?: Ref<ReaderWebHandle> }>;

const styles = StyleSheet.create({
  reader: { flex: 1 },
  surface: { flex: 1 },
  web: { flex: 1, backgroundColor: "transparent" },
  opening: { alignItems: "center", justifyContent: "center" },
  error: { position: "absolute", alignSelf: "center", maxWidth: "88%", zIndex: 15, borderRadius: 14, overflow: "hidden", paddingHorizontal: 16, paddingVertical: 10, fontSize: 14 },
  notice: {
    position: "absolute", alignSelf: "center", zIndex: 15, borderRadius: 18, overflow: "hidden",
    paddingHorizontal: 16, paddingVertical: 8, fontSize: 14, fontWeight: "500",
  },
  margin: { position: "absolute", bottom: 0, alignSelf: "center", width: "70%", alignItems: "center", justifyContent: "center", zIndex: 9 },
  numbers: { fontVariant: ["tabular-nums"] },
  foot: { position: "absolute", left: 0, right: 0, bottom: 0, zIndex: 11, alignItems: "center", gap: 10 },
  status: { alignSelf: "stretch", alignItems: "center", gap: 6 },
});
