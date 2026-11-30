import { useEffect, useRef, useState, type ComponentType, type Ref } from "react";
import AsyncStorage from "@react-native-async-storage/async-storage";
import {
  ActivityIndicator,
  AppState,
  BackHandler,
  Keyboard,
  KeyboardAvoidingView,
  Linking,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import WebView, { type WebViewMessageEvent, type WebViewProps } from "react-native-webview";
import type { HighlightRecord, NoteRecord } from "../contract/types";
import { captureAnchor } from "../highlight/selection";
import { normalizeEpubSection } from "../highlight/epubSection";
import { addHighlight, autoReanchorOnOpen, persistReanchoredHighlight, removeHighlight, saveNote } from "../highlight/store";
import { parseViewerMessage } from "../reader/bridge";
import { recordViewerPerfMark } from "../reader/perfMarks";
import { parseTestSelectUrl, type TestSelectRequest } from "../reader/testSelect";
import { isTestSelectEnabled, SHOW_HIGHLIGHT_HARNESS } from "./devFlags";
import type { HostToViewer, ViewerHighlight } from "../reader/bridge";
import { File } from "expo-file-system";
import { viewerRoot } from "../reader/installViewer";
import { emptyShelf, serializeShelf } from "../reader/shelf";
import {
  hasPendingPublish,
  mergeSyncedShelf,
  onPublishDrained,
  queueShelfWrite,
  readShelf,
  resumeShelfPublishes,
  type ShelfChange,
} from "../reader/shelfWrites";
import type { BookShelf } from "../reader/shelf";
import { makeId } from "../reader/ids";
import { parseProgress, progressKey, serializeProgress, type BookProgress } from "../library/progress";
import type { LibraryBook } from "../library/catalog";
import { epubChapterKey } from "../sync/engine";
import { useSync } from "../sync/SyncProvider";
import { SyncStatusChip } from "../sync/SyncStatusChip";
import { unpairedStatus } from "../sync/controller";
import type { Locator } from "../sync/wire";
import { tokens } from "./tokens";
import type { JumpTo } from "./navigation";
import { PositionToast } from "./ResumeToast";
import { applyResume as planResume, priorLocator, type PositionToastView } from "./resumeOffer";

function byteLengthFromBase64(base64: string): number {
  const padding = base64.endsWith("==") ? 2 : base64.endsWith("=") ? 1 : 0;
  return Math.floor((base64.length * 3) / 4) - padding;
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
  jumpTo,
}: {
  book: LibraryBook;
  loadBase64: () => Promise<string>;
  onBack: () => void;
  onOpenNotebook: () => void;
  jumpTo?: JumpTo;
}) {
  const sync = useSync();
  const syncRef = useRef(sync);
  const insets = useSafeAreaInsets();
  const webRef = useRef<ReaderWebHandle>(null);
  const shelfRef = useRef<BookShelf>(emptyShelf());
  const bookBytesRef = useRef(book.size);
  const jumpRef = useRef(jumpTo);
  const progressRef = useRef<BookProgress | null>(null);
  const openedRef = useRef(false);
  const corpusReadyRef = useRef(false);
  const pendingTestSelectRef = useRef<TestSelectRequest | null>(null);
  const toastTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const undoTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const activeIdRef = useRef<string | null>(null);
  const draftRef = useRef("");
  const loadedRef = useRef(false);
  const backLocatorRef = useRef<Locator | null>(null);
  const lastLocationRef = useRef<{
    format?: string;
    page?: number;
    pageCount?: number;
    section?: string;
    cfi?: string;
    progression?: number;
  }>({});
  const [shelf, setShelf] = useState<BookShelf>(emptyShelf());
  const [uri, setUri] = useState<string | null>(null);
  const [base64, setBase64] = useState<string | null>(null);
  const [workerSource, setWorkerSource] = useState<string | null>(null);
  const [activeId, setActiveId] = useState<string | null>(null);
  const [draft, setDraftState] = useState("");
  const [removed, setRemoved] = useState<RemovedHighlight | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [toast, setToast] = useState<PositionToastView | null>(null);
  const [publishDrains, setPublishDrains] = useState(0);
  const [location, setLocation] = useState<{ page?: number; pageCount?: number; section?: string; cfi?: string }>({});

  const active = shelf.highlights.find((highlight) => highlight.id === activeId) ?? null;
  const activeNote = shelf.notes.find((note) => note.id === active?.id);
  const status = sync?.status ?? unpairedStatus;

  function send(message: HostToViewer) {
    const payload = JSON.stringify(message);
    webRef.current?.injectJavaScript(`window.__hostMessage(${JSON.stringify(payload)}); true;`);
  }

  function gotoLocator(locator: Locator) {
    if (locator.format === "pdf") send({ type: "goto", page: locator.page });
    else send({ type: "goto", cfi: locator.cfi });
  }

  /** The sync intent of going from `previous` to `next`, or null when nothing syncable changed. */
  function shelfChange(previous: BookShelf, next: BookShelf): ShelfChange | null {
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
      return !prev || JSON.stringify(prev) !== JSON.stringify(highlight);
    });
    const putNotes = next.notes.filter((note) => {
      const prev = prevNotes.get(note.id);
      return !prev || JSON.stringify(prev) !== JSON.stringify(note);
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
      deleteHighlights,
      deleteNotes,
      putHighlights,
      putNotes,
    };
  }

  /**
   * Shows the change at once, then queues its storage write and sync intent on the book's write
   * queue (see shelfWrites.ts). The queue outlives this screen and journals the intent, so writes
   * reach storage and the outbox in action order, across reopening the book and restarts.
   */
  function commit(next: BookShelf, options?: { skipSync?: boolean }): Promise<void> {
    const previous = shelfRef.current;
    shelfRef.current = next;
    setShelf(next);
    const controller = syncRef.current;
    const change = options?.skipSync || !controller ? null : shelfChange(previous, next);
    const queued = queueShelfWrite(book.fingerprint, serializeShelf(next), change ?? undefined, controller);
    return queued.stored;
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
    let cancelled = false;
    void (async () => {
      try {
        // A save from an earlier visit may still be queued; it wins over what storage has.
        // Reading also loads changes journaled before a restart and starts replaying them.
        const loaded = await readShelf(book.fingerprint, syncRef.current);
        // Protect unpublished records per-record while still merging unrelated remote records.
        const saved = syncRef.current
          ? mergeSyncedShelf(book.fingerprint, loaded, (current) => syncRef.current!.mergeShelf(current, book.fingerprint))
          : loaded;
        const progress = parseProgress(await AsyncStorage.getItem(progressKey(book.fingerprint)));
        const root = await viewerRoot();
        const encoded = await loadBase64();
        const worker = book.format === "pdf" ? await new File(root, "pdfjs", "pdf.worker.min.mjs").text() : null;
        if (cancelled) return;
        bookBytesRef.current = byteLengthFromBase64(encoded);
        shelfRef.current = saved;
        loadedRef.current = true;
        progressRef.current = progress;
        lastLocationRef.current = {};
        corpusReadyRef.current = false;
        pendingTestSelectRef.current = null;
        setShelf(saved);
        setBase64(encoded);
        setWorkerSource(worker);
        setUri(fileUri(root.uri, book.format === "pdf" ? "pdf.html" : "epub.html"));
      } catch (cause) {
        if (!cancelled) setError(cause instanceof Error ? cause.message : String(cause));
      }
    })();
    return () => {
      cancelled = true;
      loadedRef.current = false;
    };
  }, [book.fingerprint, book.format, loadBase64]);

  // Re-run the sync merge whenever this book's queued changes have all reached the outbox.
  useEffect(
    () => onPublishDrained(book.fingerprint, () => setPublishDrains((count) => count + 1)),
    [book.fingerprint],
  );

  useEffect(() => {
    const controller = syncRef.current;
    if (!controller) return;
    // Before the shelf loads, merging into the empty placeholder would write only remote records.
    if (!loadedRef.current) return;
    // Retry unpublished changes while still merging unrelated remote records per record.
    if (hasPendingPublish(book.fingerprint)) {
      resumeShelfPublishes(book.fingerprint, controller);
    }
    const merged = mergeSyncedShelf(book.fingerprint, shelfRef.current, (current) =>
      controller.mergeShelf(current, book.fingerprint),
    );
    const serialized = serializeShelf(merged);
    if (serialized === serializeShelf(shelfRef.current)) return;
    shelfRef.current = merged;
    setShelf(merged);
    queueShelfWrite(book.fingerprint, serialized);
    const payload = JSON.stringify({ type: "restore", highlights: merged.highlights.map(toViewer) });
    webRef.current?.injectJavaScript(`window.__hostMessage(${JSON.stringify(payload)}); true;`);
  }, [book.fingerprint, sync, sync?.isPaired, sync?.status.lastSyncedAt, publishDrains, uri]);

  function setDraft(text: string) {
    draftRef.current = text;
    setDraftState(text);
  }

  function setActive(id: string | null) {
    activeIdRef.current = id;
    setActiveId(id);
  }

  /**
   * Saves the open sheet's draft when it differs from the stored note.
   * Implicit dismissals never delete a note: an emptied draft is only
   * applied by the explicit "Remove note" button.
   */
  function flushDraft(): boolean {
    const targetId = activeIdRef.current;
    if (!targetId) return false;
    const body = draftRef.current;
    if (body.trim().length === 0) return false;
    const current = shelfRef.current;
    const stored = current.notes.find((note) => note.id === targetId)?.body ?? "";
    if (body.trim() === stored.trim()) return false;
    const saved = saveNote(current.highlights, current.notes, targetId, body, new Date().toISOString());
    if (!saved) return false;
    void commit({ ...current, highlights: saved.highlights, notes: saved.notes });
    setNotice("Note saved");
    return true;
  }

  /** Opens (or switches) the sheet. Switching saves the previous highlight's draft first. */
  function openSheet(id: string) {
    if (activeIdRef.current && activeIdRef.current !== id) flushDraft();
    setActive(id);
    setDraft(shelfRef.current.notes.find((note) => note.id === id)?.body ?? "");
  }

  function dismissSheet() {
    flushDraft();
    setActive(null);
    setDraft("");
  }

  // Listeners registered once call the latest render's closures through these refs.
  const flushDraftRef = useRef(flushDraft);
  const dismissSheetRef = useRef(dismissSheet);
  useEffect(() => {
    flushDraftRef.current = flushDraft;
    dismissSheetRef.current = dismissSheet;
  });

  function leaveReader(go: () => void) {
    flushDraft();
    go();
  }

  useEffect(() => {
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      if (activeIdRef.current) {
        dismissSheetRef.current();
        return true;
      }
      onBack();
      return true;
    });
    return () => subscription.remove();
  }, [onBack]);

  useEffect(() => {
    // Android can kill a backgrounded app; keep the draft before that happens.
    const subscription = AppState.addEventListener("change", (state) => {
      if (state !== "active") flushDraftRef.current();
    });
    return () => subscription.remove();
  }, []);

  useEffect(() => {
    return () => {
      // Leaving by any route (navigation, book switch) keeps the open sheet's draft.
      flushDraftRef.current();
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

  function showToast(view: PositionToastView) {
    setToast(view);
    if (toastTimer.current) clearTimeout(toastTimer.current);
    toastTimer.current = setTimeout(() => setToast(null), view.durationMs);
  }

  function applyJump(target: JumpTo | undefined) {
    if (!target) return;
    const highlight = target.highlightId
      ? shelfRef.current.highlights.find((item) => item.id === target.highlightId)
      : undefined;
    if (highlight?.page) send({ type: "goto", page: highlight.page });
    else if (highlight?.cfi) send({ type: "goto", cfi: highlight.cfi });
    else if (target.locator) gotoLocator(target.locator);
    if (highlight) openSheet(highlight.id);
  }

  async function applyResume() {
    if (openedRef.current) return;
    openedRef.current = true;
    const target = jumpRef.current;
    if (target?.highlightId || target?.locator) {
      applyJump(target);
      return;
    }
    const controller = syncRef.current;
    const saved = progressRef.current;
    const prior = priorLocator(book.format, saved);
    const here =
      book.format === "pdf"
        ? { page: saved?.page }
        : { chapterKey: saved?.chapterKey };
    const offer = controller ? await controller.openBook(book.fingerprint, here) : null;
    const planned = planResume(offer, prior);
    if (planned.jump) {
      gotoLocator(planned.jump);
      if (planned.jump.format === "pdf") {
        void persistProgress({ page: planned.jump.page });
      } else {
        void persistProgress({
          chapterKey: epubChapterKey(planned.jump.cfi),
          progression: planned.jump.progression,
        });
      }
    }
    if (planned.toast) showToast(planned.toast);
  }

  function onViewerMessage(raw: string) {
    const message = parseViewerMessage(raw);
    if (!message) return;
    if (message.type === "ready") {
      if (!base64) return;
      if (book.format === "pdf") {
        if (!workerSource) return;
        send({ type: "open-pdf", base64, workerSource });
      } else {
        send({ type: "open-epub", base64 });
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
      const current = shelfRef.current;
      const restored = autoReanchorOnOpen(current.highlights, current.notes, message.slices);
      const next =
        restored.reanchoredIds.length > 0
          ? { ...current, highlights: restored.highlights, notes: restored.notes }
          : current;
      // SYNC_SPEC §3.2: automatic re-anchors on open stay local until the user edits the record.
      if (restored.reanchoredIds.length > 0) void commit(next, { skipSync: true });
      send({ type: "restore", highlights: next.highlights.map(toViewer) });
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
      const held = backLocatorRef.current;
      if (held) {
        const arrived =
          held.format === "pdf"
            ? message.format === "pdf" && message.page === held.page
            : message.format === "epub" && message.cfi === held.cfi;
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
      } else {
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
            { chapterKey: epubChapterKey(message.cfi), progression: message.progression },
            { format: "epub", cfi: message.cfi, progression: message.progression },
          );
        }
      }
      return;
    }
    if (message.type === "error") {
      setError(message.message);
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
        openSheet(added.entry.id);
        setNotice(null);
      }
      return;
    }
    if (message.type === "open-highlight") {
      if (shelfRef.current.highlights.some((highlight) => highlight.id === message.id)) {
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
    // Removal takes the note with it; fold an unsaved draft in first so Undo brings it back too.
    flushDraft();
    const latest = shelfRef.current;
    const highlightIndex = latest.highlights.findIndex((highlight) => highlight.id === targetId);
    if (highlightIndex < 0) return;
    const noteIndex = latest.notes.findIndex((note) => note.id === targetId);
    const snapshot: RemovedHighlight = {
      highlight: latest.highlights[highlightIndex],
      highlightIndex,
      note: noteIndex >= 0 ? latest.notes[noteIndex] : null,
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

  function scramble() {
    const targetId = active?.id;
    if (!targetId) return;
    const current = shelfRef.current;
    const highlights = current.highlights.map((highlight) =>
      highlight.id === targetId
        ? {
            ...highlight,
            page: book.format === "pdf" ? 99 : highlight.page,
            cfi: book.format === "epub" ? "epubcfi(/6/98!/4,/1:0,/1:1)" : highlight.cfi,
          }
        : highlight,
    );
    void commit({ ...current, highlights });
    setNotice("Hint scrambled. Re-anchor by quote to find the passage again.");
  }

  function reanchor() {
    if (!active) return;
    send({
      type: "locate",
      id: active.id,
      quote: active.quote,
      prefix: active.prefix,
      suffix: active.suffix,
    });
  }

  const pageLabel =
    book.format === "pdf" && location.page
      ? location.pageCount
        ? `p. ${location.page} of ${location.pageCount}`
        : `p. ${location.page}`
      : location.section || (book.format === "epub" ? "EPUB" : book.format.toUpperCase());

  return (
    <View style={styles.reader}>
      <View style={styles.header}>
        <Pressable testID="reader-library" accessibilityLabel="Library" onPress={() => leaveReader(onBack)} style={styles.back}>
          <Text style={styles.buttonLabelDark}>‹</Text>
        </Pressable>
        <Text testID="reader-title" style={styles.readerTitle} numberOfLines={1}>
          {book.title}
        </Text>
        <Pressable testID="reader-notebook" accessibilityLabel="Notebook" onPress={() => leaveReader(onOpenNotebook)} style={styles.back}>
          <Text style={styles.notebookLabel}>Notebook</Text>
        </Pressable>
        <SyncStatusChip status={status} />
      </View>
      {error ? <Text testID="reader-error" style={styles.error}>{error}</Text> : null}
      <View style={styles.surface}>
        {uri && base64 && (book.format === "epub" || workerSource) ? (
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
          <ActivityIndicator style={styles.spinner} />
        )}
        {notice ? <Text testID="reader-notice" style={styles.notice}>{notice}</Text> : null}
        <Text style={[styles.pageLabel, { bottom: insets.bottom + 8 }]} testID="reader-position">
          {pageLabel}
        </Text>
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
              } else {
                setLocation((current) => ({ ...current, cfi: prior.cfi }));
                void persistProgress(
                  { chapterKey: epubChapterKey(prior.cfi), progression: prior.progression },
                  prior,
                );
              }
            }}
            onDismiss={() => setToast(null)}
          />
        ) : null}
        {removed ? (
          <View testID="undo-remove-toast" style={[styles.undoToast, { bottom: insets.bottom + 32 }]}>
            <Text style={styles.undoLead}>
              {removed.note ? "Highlight and note removed" : "Highlight removed"}
            </Text>
            <Pressable
              testID="undo-remove-highlight"
              accessibilityRole="button"
              accessibilityLabel="Undo remove highlight"
              onPress={undoRemove}
              style={styles.undoButton}
            >
              <Text style={styles.undoAction}>Undo</Text>
            </Pressable>
          </View>
        ) : null}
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
              style={styles.backdrop}
            />
            <View testID="highlight-sheet" style={[styles.sheet, { paddingBottom: insets.bottom + 12 }]}>
              <Pressable onPress={() => Keyboard.dismiss()} accessibilityLabel="Dismiss handle">
                <View style={styles.handle} />
              </Pressable>
              <Pressable onPress={() => Keyboard.dismiss()} accessibilityRole="button" accessibilityLabel="Highlight heading">
                <Text style={styles.cardHeading}>Highlight</Text>
              </Pressable>
              <Text style={styles.quote}>“{active.quote}”</Text>
              <Text style={styles.sheetCaption}>
                {active.page ? `Page ${active.page}` : active.section ? active.section : "No location hint"}
                {activeNote ? " · note attached" : ""}
              </Text>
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
                      active.color === swatch.id ? styles.swatchOn : null,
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
                style={styles.input}
                value={draft}
              />
              <View style={styles.actions}>
                <Pressable
                  testID="save-note"
                  accessibilityLabel={draft.trim().length === 0 && activeNote ? "Remove note" : "Save note"}
                  onPress={saveActiveNote}
                  style={styles.button}
                >
                  <Text style={styles.buttonLabel}>
                    {draft.trim().length === 0 && activeNote ? "Remove note" : "Save note"}
                  </Text>
                </Pressable>
                <Pressable
                  testID="remove-highlight"
                  accessibilityLabel="Remove highlight"
                  onPress={removeActive}
                  style={styles.buttonSecondary}
                >
                  <Text style={styles.buttonLabelDark}>Remove highlight</Text>
                </Pressable>
                {SHOW_HIGHLIGHT_HARNESS ? (
                  <>
                    <Pressable onPress={scramble} style={styles.buttonSecondary}>
                      <Text style={styles.buttonLabelDark}>Scramble hint</Text>
                    </Pressable>
                    <Pressable onPress={reanchor} style={styles.buttonSecondary}>
                      <Text style={styles.buttonLabelDark}>Re-anchor by quote</Text>
                    </Pressable>
                  </>
                ) : null}
              </View>
            </View>
          </KeyboardAvoidingView>
        ) : null}
      </View>
    </View>
  );
}

type ReaderWebHandle = { injectJavaScript: (script: string) => void };

const ReaderWeb = WebView as unknown as ComponentType<WebViewProps & { ref?: Ref<ReaderWebHandle> }>;

const styles = StyleSheet.create({
  reader: { flex: 1, backgroundColor: tokens.canvas },
  header: {
    flexDirection: "row",
    alignItems: "center",
    gap: 8,
    paddingHorizontal: 14,
    paddingVertical: 10,
    borderBottomWidth: 1,
    borderBottomColor: tokens.line,
  },
  readerTitle: {
    flex: 1,
    minWidth: 0,
    color: tokens.ink,
    fontSize: 15,
    fontWeight: "600",
  },
  notebookLabel: { color: tokens.ink, fontSize: 13, fontWeight: "600" },
  cardHeading: {
    color: tokens.ink,
    fontSize: tokens.type.heading.size,
    fontWeight: tokens.type.heading.weight,
    lineHeight: tokens.type.heading.lineHeight,
  },
  quote: { color: tokens.ink, fontSize: tokens.type.quote.size, lineHeight: tokens.type.quote.lineHeight },
  web: { flex: 1, backgroundColor: tokens.canvas },
  spinner: { marginTop: tokens.space[5] },
  error: { color: "#EB5757", paddingHorizontal: tokens.space[3] },
  surface: { flex: 1 },
  notice: {
    color: "#636366",
    fontSize: tokens.type.caption.size,
    lineHeight: tokens.type.caption.lineHeight,
    paddingHorizontal: tokens.space[3],
  },
  pageLabel: {
    position: "absolute",
    left: 0,
    right: 0,
    textAlign: "center",
    fontSize: 12,
    color: "#8E8E93",
  },
  undoToast: {
    position: "absolute",
    left: 14,
    right: 14,
    paddingVertical: 10,
    paddingHorizontal: 12,
    borderRadius: tokens.radius.card,
    backgroundColor: tokens.ink,
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    gap: 8,
  },
  undoLead: { flex: 1, fontSize: 13, color: tokens.paper },
  undoButton: { minHeight: tokens.touchTarget, minWidth: tokens.touchTarget, justifyContent: "center", alignItems: "center" },
  undoAction: { color: tokens.paper, fontWeight: "700", fontSize: 14 },
  sheetOverlay: {
    ...StyleSheet.absoluteFill,
    justifyContent: "flex-end",
  },
  backdrop: { flex: 1, backgroundColor: "rgba(0, 0, 0, 0.2)" },
  sheet: {
    backgroundColor: tokens.paper,
    borderTopLeftRadius: tokens.radius.sheet,
    borderTopRightRadius: tokens.radius.sheet,
    padding: tokens.space[3],
    gap: tokens.space[2],
  },
  handle: {
    alignSelf: "center",
    width: 36,
    height: 5,
    borderRadius: 3,
    backgroundColor: tokens.line,
    marginBottom: tokens.space[1],
  },
  sheetCaption: {
    color: "#636366",
    fontSize: tokens.type.caption.size,
    lineHeight: tokens.type.caption.lineHeight,
    textAlign: "left",
  },
  swatches: { flexDirection: "row", flexWrap: "wrap", gap: tokens.space[2] },
  swatch: { width: tokens.touchTarget, height: tokens.touchTarget, borderRadius: tokens.touchTarget / 2 },
  swatchOn: { borderWidth: 3, borderColor: tokens.ink },
  input: {
    minHeight: 72,
    borderWidth: 1,
    borderColor: tokens.line,
    borderRadius: tokens.radius.card,
    padding: tokens.space[2],
    color: tokens.ink,
    fontSize: tokens.type.body.size,
    textAlignVertical: "top",
  },
  actions: { flexDirection: "row", flexWrap: "wrap", gap: tokens.space[2] },
  button: {
    minHeight: tokens.touchTarget,
    paddingHorizontal: tokens.space[3],
    borderRadius: tokens.radius.card,
    backgroundColor: tokens.ink,
    alignItems: "center",
    justifyContent: "center",
  },
  buttonSecondary: {
    minHeight: tokens.touchTarget,
    paddingHorizontal: tokens.space[3],
    borderRadius: tokens.radius.card,
    backgroundColor: tokens.paper,
    borderWidth: 1,
    borderColor: tokens.line,
    alignItems: "center",
    justifyContent: "center",
  },
  buttonLabel: { color: tokens.paper, fontSize: tokens.type.body.size, fontWeight: "600" },
  buttonLabelDark: { color: tokens.ink, fontSize: 18, fontWeight: "600" },
  back: {
    minHeight: tokens.touchTarget,
    minWidth: tokens.touchTarget,
    justifyContent: "center",
    alignItems: "center",
  },
});
