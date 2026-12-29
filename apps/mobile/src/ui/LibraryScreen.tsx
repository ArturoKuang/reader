import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { ActivityIndicator, FlatList, Pressable, RefreshControl, StyleSheet, Text, View } from "react-native";
import AsyncStorage from "@react-native-async-storage/async-storage";
import * as DocumentPicker from "expo-document-picker";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { NotABookError, prepareBook, type IncomingBook, type PreparedBook } from "../library/addBook";
import { buildLibrary, lastLine, lastPlace, librarySubtitle, parseBookFormat, type LibraryBook, type LibraryCounts } from "../library/catalog";
import { parseProgress, progressKey, type BookProgress } from "../library/progress";
import { sampleBooks } from "../library/samples";
import { cachedShaSet, discardIncomingCopy, readIncomingBytes, writeAddedBook } from "../reader/bookCache";
import { coverUri } from "../reader/bookText";
import { readShelf } from "../reader/shelfWrites";
import { loadReviewCountForBooks } from "../notebook/learningStore";
import type { WordRecord } from "../contract/types";
import { ownWords } from "../shared/ownWords";
import { useSync } from "./sync/SyncProvider";
import { SyncSheet, SyncStatusChip } from "./sync/SyncStatusChip";
import { unpairedStatus } from "../sync/controller";
import { highlightFromPayload, noteFromPayload, wordFromPayload } from "../sync/payload";
import type { ReadElsewhere } from "../sync/engine";
import type { OpenConflict } from "../sync/wire";
import { useTheme } from "./ThemeProvider";
import { availableReleaseOf } from "../updater/controller";
import { useUpdater } from "../updater/UpdaterProvider";
import { ReviewBanner } from "./ReviewBanner";
import { UpdateBanner } from "./UpdateBanner";
import { UpdateSheet } from "./UpdateSheet";
import { BookCover } from "./BookCover";
import { homeKind, TAB_BAR, useHomeLayout } from "./homeLayout";
import { Icon } from "./Icon";
import { PageTitle, PaperAction, layout, typeRamp } from "./Paper";
import { ShelfBook } from "./ShelfBook";
import { serif } from "./typography";

/** Sync has something to ask of the reader. Its everyday state stays at the end of the shelf. */
const NEEDS_ATTENTION = ["conflict", "error", "storageFull"];

export function LibraryScreen({
  active = true,
  error,
  onOpenBook,
  onBooksChange,
  onOpenConflict,
  onOpenSettings,
  onOpenReview,
  downloadingId,
  incoming,
  onIncomingHandled,
}: {
  /** On screen. What changed in the meantime is read when it comes back. */
  active?: boolean;
  error?: string | null;
  onOpenBook: (book: LibraryBook) => void;
  onBooksChange?: (books: readonly LibraryBook[]) => void;
  onOpenConflict?: (conflict: OpenConflict, book: LibraryBook) => void;
  onOpenSettings?: (books: readonly LibraryBook[]) => void;
  onOpenReview?: (books: readonly LibraryBook[]) => void;
  downloadingId?: string | null;
  /** A file shared to Reader or opened in it. It is added, then opened. */
  incoming?: IncomingBook | null;
  onIncomingHandled?: () => void;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const home = useHomeLayout();
  const updater = useUpdater();
  const insets = useSafeAreaInsets();
  const status = sync?.status ?? unpairedStatus;
  const [books, setBooks] = useState<LibraryBook[]>([]);
  const [dueReviewCount, setDueReviewCount] = useState(0);
  const [refreshing, setRefreshing] = useState(false);
  const [adding, setAdding] = useState(false);
  const [syncOpen, setSyncOpen] = useState(false);
  const [updatesOpen, setUpdatesOpen] = useState(false);
  const [notice, setNotice] = useState<{ text: string; error: boolean; open?: LibraryBook } | null>(null);

  useEffect(() => {
    if (books.length) onBooksChange?.(books);
  }, [books, onBooksChange]);

  const computeBooks = useCallback(async (): Promise<LibraryBook[]> => {
    const remote = sync?.books ?? [];
    const fingerprints = new Set<string>([
      ...sampleBooks.map((sample) => sample.fingerprint),
      ...remote.map((item) => item.bookId),
    ]);
    const counts: Record<string, LibraryCounts> = {};
    const progress: Record<string, BookProgress | null> = {};
    const elsewhere: Record<string, ReadElsewhere | null> = {};
    await Promise.all([...fingerprints].map(async (id) => {
      const [shelf, place] = await Promise.all([readShelf(id), AsyncStorage.getItem(progressKey(id))]);
      const merged = sync ? sync.mergeShelf(shelf, id) : shelf;
      const records = sync?.recordsFor(id) ?? [];
      const highlightIds = new Set(merged.highlights.map((highlight) => highlight.id));
      const noteIds = new Set(merged.notes.map((note) => note.id));
      for (const record of records) {
        if (record.deleted) continue;
        if (record.kind === "highlight" && highlightFromPayload(record.id, record.payload)) highlightIds.add(record.id);
        if (record.kind === "note" && noteFromPayload(record.id, record.payload)?.body.trim()) noteIds.add(record.id);
      }
      counts[id] = { highlights: highlightIds.size, notes: noteIds.size };
      progress[id] = parseProgress(place);
      elsewhere[id] = sync?.readElsewhere?.(id) ?? null;
    }));
    const cached = cachedShaSet([
      ...sampleBooks.map((sample) => ({ sha256: sample.sha256, format: sample.format })),
      ...remote.flatMap((item) => {
        const format = parseBookFormat(item.format);
        return format ? [{ sha256: item.sha256, format }] : [];
      }),
    ]);
    for (const sample of sampleBooks) cached.add(sample.sha256);
    return buildLibrary({
      samples: sampleBooks,
      remote,
      pausedBookIds: status.pausedBookIds,
      counts,
      progress,
      elsewhere,
      cachedSha: cached,
      uploads: sync?.uploads,
      coverOf: coverUri,
    });
  }, [status.pausedBookIds, sync]);

  // Showing the samples alone first would make the whole shelf jump.
  const reading = active && sync?.ready !== false;
  useEffect(() => {
    if (!reading) return;
    let cancelled = false;
    void computeBooks().then((next) => {
      if (!cancelled) setBooks(next);
    });
    return () => {
      cancelled = true;
    };
  }, [computeBooks, reading]);

  useEffect(() => {
    if (!onOpenReview || !reading) return;
    let cancelled = false;
    const hasMerge = typeof sync?.mergeShelf === "function";
    const hasRecords = typeof sync?.recordsFor === "function";
    void computeBooks().then(async (next) => {
      const count = await loadReviewCountForBooks(
        next,
        (book, localNotes) => (
          hasMerge && sync
            ? sync.mergeShelf({ lastColor: 1, highlights: [], notes: localNotes }, book.fingerprint).notes
            : localNotes
        ),
        (book) => {
          if (!hasRecords || !sync) return [];
          const words = new Map<string, WordRecord>();
          for (const record of sync.recordsFor(book.fingerprint)) {
            if (record.kind !== "word" || record.deleted) continue;
            const word = wordFromPayload(record.id, record.payload);
            if (word) words.set(word.id, word);
          }
          return [...words.values()];
        },
        Date.now() / 1_000,
      );
      if (!cancelled) setDueReviewCount(count);
    });
    return () => {
      cancelled = true;
    };
  }, [computeBooks, onOpenReview, reading, sync]);

  const addBook = useCallback(
    async (file: IncomingBook, openAfter: boolean) => {
      setAdding(true);
      setNotice(null);
      try {
        if (!sync) throw new Error("Reader is still starting. Try again in a moment.");
        const bytes = await readIncomingBytes(file.uri).catch(() => {
          throw new Error("Reader couldn't read it. Try sharing it again.");
        });
        const prepared = await prepareBook(bytes, file);
        const known = books.find((book) => book.sha256 === prepared.sha256 && book.format === prepared.format);
        if (!known?.cached) await writeAddedBook(prepared.sha256, prepared.format, bytes);
        discardIncomingCopy(file.uri);
        if (known) {
          const target = known.cached ? known : { ...known, cached: true };
          if (openAfter) onOpenBook(target);
          else setNotice({ text: "Already in your library", error: false, open: target });
          return;
        }
        const { bookId, existing } = await sync.importBook(prepared);
        const added = addedBook(prepared, bookId, existing || prepared.format === "html" ? null : "queued");
        if (openAfter) onOpenBook(added);
        else if (existing) setNotice({ text: "Already in your library", error: false, open: added });
        else setNotice({ text: `Added “${prepared.title}”`, error: false });
      } catch (cause) {
        const text =
          cause instanceof NotABookError
            ? cause.message
            : `Couldn't add this file. ${cause instanceof Error ? cause.message : String(cause)}`;
        setNotice({ text, error: true });
      } finally {
        setAdding(false);
      }
    },
    [books, onOpenBook, sync],
  );

  // Library refreshes can recreate addBook while an incoming file is still being imported.
  const handledIncoming = useRef<IncomingBook | null>(null);
  useEffect(() => {
    if (!incoming) {
      handledIncoming.current = null;
      return;
    }
    if (!sync || handledIncoming.current === incoming) return;
    const task = setTimeout(() => {
      handledIncoming.current = incoming;
      onIncomingHandled?.();
      void addBook(incoming, true);
    }, 0);
    return () => clearTimeout(task);
  }, [addBook, incoming, onIncomingHandled, sync]);

  async function pickBook() {
    const result = await DocumentPicker.getDocumentAsync({
      type: ["application/pdf", "application/epub+zip", "text/html", "text/markdown", "text/x-markdown", "text/plain"],
      copyToCacheDirectory: true,
      multiple: false,
    });
    if (result.canceled || result.assets.length === 0) return;
    const asset = result.assets[0];
    await addBook({ uri: asset.uri, name: asset.name }, false);
  }

  async function onRefresh() {
    setRefreshing(true);
    try {
      await sync?.syncNow();
      await sync?.refreshLibrary();
      setBooks(await computeBooks());
    } finally {
      setRefreshing(false);
    }
  }

  // A book read on another device is fetched when it is opened here.
  const recent = books.reduce<LibraryBook | undefined>((latest, book) =>
    (book.cached || (book.readOn && !book.notReady)) && book.progress !== 1 && book.lastReadAt > (latest?.lastReadAt ?? 0) ? book : latest, undefined);
  const shelf = useMemo(() => books.filter((book) => book !== recent), [books, recent]);
  const chip = <SyncStatusChip status={status} onPress={() => {
    if (status.state === "error") void sync?.retryNow();
    setSyncOpen(true);
  }} />;
  const attention = NEEDS_ATTENTION.includes(status.state);

  function openUpdates() {
    setUpdatesOpen(true);
    if (updater?.state.kind === "idle") void updater.checkForUpdates(true);
  }

  return (
    <View style={[styles.screen, { backgroundColor: palette.paper }]} testID="library-screen">
      <FlatList
        testID="library-list"
        key={home.columns}
        numColumns={home.columns}
        data={shelf}
        keyExtractor={(book) => book.id}
        initialNumToRender={12}
        windowSize={5}
        style={{ width: "100%", maxWidth: home.maxWidth }}
        contentContainerStyle={{ paddingHorizontal: home.gutter, paddingTop: home.top, paddingBottom: home.bottom }}
        columnWrapperStyle={{ gap: home.gap, marginBottom: home.wide ? 34 : 22 }}
        refreshControl={<RefreshControl refreshing={refreshing} onRefresh={() => void onRefresh()} />}
        ListHeaderComponent={
          <>
            <PageTitle title="Library">
              {onOpenSettings ? (
                <PaperAction testID="library-settings" label="Settings" icon="settings" iconOnly onPress={() => onOpenSettings(books)} />
              ) : null}
              {homeKind === "android" ? null : <AddBook busy={adding} onPress={() => void pickBook()} />}
            </PageTitle>
            {updater?.shouldShowBanner ? (
              <UpdateBanner state={updater.state} onOpen={() => setUpdatesOpen(true)} onDismiss={() => updater.dismissBanner()} />
            ) : null}
            {onOpenReview && dueReviewCount > 0 ? (
              <ReviewBanner dueCount={dueReviewCount} onPress={() => onOpenReview(books)} />
            ) : null}
            {attention ? chip : null}
            {error ? <Text accessibilityLiveRegion="polite" style={[styles.notice, { color: palette.statusError }]}>{error}</Text> : null}
            {notice ? (
              <View style={styles.noticeRow}>
                <Text testID="library-notice" accessibilityLiveRegion="polite"
                  style={[styles.notice, styles.noticeText, { color: notice.error ? palette.statusError : palette.ink }]}>
                  {notice.text}
                </Text>
                {notice.open ? (
                  <PaperAction testID="library-notice-open" label="Open" accessibilityLabel={`Open ${notice.open.title}`}
                    onPress={() => {
                      const book = notice.open;
                      setNotice(null);
                      if (book) onOpenBook(book);
                    }} />
                ) : null}
              </View>
            ) : null}
            {!sync?.isPaired && books.some((book) => book.upload) ? (
              <Text testID="library-pair-banner" style={[styles.notice, { color: palette.ink }]}>
                Pair with your Mac to back up this book
              </Text>
            ) : null}
            {books.some((book) => book.upload === "failed") ? (
              <View style={styles.noticeRow}>
                <Text style={[styles.notice, styles.noticeText, { color: palette.statusError }]}>A book could not be sent to your Mac.</Text>
                <PaperAction testID="library-retry" label="Try again" onPress={() => void sync?.retryNow()} />
              </View>
            ) : null}
            {recent ? <Resume book={recent} busy={downloadingId === recent.id} onPress={() => onOpenBook(recent)} /> : null}
          </>
        }
        renderItem={({ item: book }) => (
          <ShelfBook testID={book.testID ?? `library-book-${book.id}`} book={book} width={home.book} busy={downloadingId === book.id} onPress={() => onOpenBook(book)} />
        )}
        ListFooterComponent={
          <View style={[styles.footer, { borderTopColor: palette.line }]}>
            {attention ? null : chip}
            {updater ? (
              <Pressable testID="library-updates-footer" accessibilityRole="button" accessibilityLabel="Check for updates" onPress={openUpdates} style={styles.updates}>
                <Text style={[typeRamp.meta, { color: palette.muted }]}>Reader {updater.currentBuild.version} · Updates</Text>
              </Pressable>
            ) : null}
          </View>
        }
      />
      {homeKind === "android" ? (
        <View style={[styles.fab, { bottom: insets.bottom + TAB_BAR + 18, backgroundColor: palette.pill }]}>
          <AddBook busy={adding} onPress={() => void pickBook()} />
        </View>
      ) : null}
      <SyncSheet
        visible={syncOpen}
        onClose={() => setSyncOpen(false)}
        status={status}
        conflicts={sync?.conflicts ?? []}
        pairingError={sync?.pairingError}
        onCheckAgain={() => void sync?.recheckStorage()}
        onSyncNow={() => void sync?.syncNow()}
        onPair={(url) => void sync?.pair(url)}
        onUnpair={() => void sync?.unpair()}
        onOpenConflict={(conflict) => {
          const book = books.find((item) => item.id === conflict.bookId || item.fingerprint === conflict.bookId);
          if (book) onOpenConflict?.(conflict, book);
        }}
        updateSummary={updater?.currentBuild.version}
        updateAvailable={updater ? availableReleaseOf(updater.state) !== null : false}
        onOpenUpdates={updater ? openUpdates : undefined}
      />
      {updater ? (
        <UpdateSheet
          visible={updatesOpen}
          state={updater.state}
          currentBuild={updater.currentBuild}
          autoCheckEnabled={updater.autoCheckEnabled}
          canSelfInstall={updater.canSelfInstall}
          onClose={() => setUpdatesOpen(false)}
          onCheckForUpdates={() => {
            void updater.checkForUpdates(true);
          }}
          onDownloadAndInstall={(release) => {
            void updater.downloadAndInstall(release);
          }}
          onOpenInstallPermissionSettings={() => {
            void updater.openInstallPermissionSettings();
          }}
          onSkipRelease={(release) => {
            void updater.skipRelease(release);
          }}
          onToggleAutoCheck={(enabled) => {
            void updater.setAutoCheckEnabled(enabled);
          }}
          onOpenReleasePage={(release) => {
            void updater.openReleasePage(release);
          }}
        />
      ) : null}
    </View>
  );
}

function AddBook({ busy, onPress }: { busy: boolean; onPress: () => void }) {
  const { palette } = useTheme();
  return (
    <Pressable testID="library-add-book" accessibilityRole="button" accessibilityLabel="Add book"
      accessibilityHint="Choose a PDF, EPUB, Markdown, or HTML file on this phone" accessibilityState={{ busy, disabled: busy }}
      disabled={busy} onPress={onPress} style={({ pressed }) => [styles.add, { opacity: pressed ? 0.62 : 1 }]}>
      {busy ? <ActivityIndicator color={palette.ink} /> : <Icon name="add" color={palette.ink} size={24} />}
    </Pressable>
  );
}

/** The book the reader left off in, with the line they stopped at. */
function Resume({ book, busy, onPress }: { book: LibraryBook; busy: boolean; onPress: () => void }) {
  const { palette, isDark } = useTheme();
  const { wide } = useHomeLayout();
  const line = lastLine(book);
  return (
    <Pressable testID={book.testID ?? `library-book-${book.id}`} accessibilityRole="button" accessibilityLabel={`Continue ${book.title}`}
      accessibilityHint={[line, book.readOn && `Last read on ${book.readOn}.`, librarySubtitle(book)].filter(Boolean).join(" ")}
      onPress={onPress} style={({ pressed }) => [styles.resume, wide && styles.wideResume, pressed && styles.pressed]}>
      <BookCover book={book} width={wide ? 176 : 108} busy={busy} />
      <View style={styles.where}>
        <Text numberOfLines={3} style={[typeRamp.book, wide && styles.wideTitle, { color: palette.ink }]}>{book.title}</Text>
        {line ? (
          <Text testID="library-last-line" style={[styles.line, wide && styles.wideLine, { color: palette.ink, borderLeftColor: ownWords(isDark).line }]}>{line}</Text>
        ) : null}
        <Text testID="library-last-place" numberOfLines={3} style={[typeRamp.meta, { color: palette.muted }]}>{lastPlace(book)}</Text>
      </View>
    </Pressable>
  );
}

/** The library row for a book just added here, before the list rebuilds. */
function addedBook(prepared: PreparedBook, bookId: string, upload: LibraryBook["upload"]): LibraryBook {
  return {
    id: bookId,
    title: prepared.title,
    format: prepared.format,
    fingerprint: prepared.format === "html" || bookId.startsWith("sha256:") ? bookId : `sha256:${prepared.sha256}`,
    sha256: prepared.sha256,
    size: prepared.size,
    docId: prepared.docId,
    filename: prepared.filename,
    source: prepared.format === "html" ? "local" : "synced",
    cached: true,
    waitingForSpace: false,
    highlightCount: 0,
    noteCount: 0,
    progress: null,
    lastReadAt: 0,
    upload,
  };
}

const styles = StyleSheet.create({
  screen: { flex: 1, alignItems: "center" },
  add: { width: 48, height: 48, alignItems: "center", justifyContent: "center" },
  fab: {
    position: "absolute", right: 18, width: 56, height: 56, borderRadius: 18, alignItems: "center", justifyContent: "center",
    elevation: 3,
  },
  noticeRow: { flexDirection: "row", alignItems: "center", gap: layout.gap },
  notice: { ...typeRamp.body, paddingBottom: layout.gap },
  noticeText: { flex: 1 },
  resume: { flexDirection: "row", alignItems: "flex-start", gap: 16, marginBottom: 30, marginTop: 4 },
  wideResume: { alignItems: "center", gap: 32, marginBottom: 38 },
  pressed: { opacity: 0.7 },
  where: { flex: 1, gap: 8 },
  line: { fontFamily: serif, fontSize: 15, lineHeight: 22, borderLeftWidth: 3, paddingLeft: 11 },
  wideTitle: { fontSize: 25, lineHeight: 31 },
  wideLine: { fontSize: 19, lineHeight: 29 },
  footer: {
    borderTopWidth: layout.hairline, flexDirection: "row", alignItems: "center", justifyContent: "space-between",
    flexWrap: "wrap", marginTop: 8, paddingTop: 4,
  },
  updates: { minHeight: layout.target, justifyContent: "center" },
});
