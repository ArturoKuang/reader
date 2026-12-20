import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  Pressable,
  RefreshControl,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from "react-native";
import AsyncStorage from "@react-native-async-storage/async-storage";
import * as DocumentPicker from "expo-document-picker";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { NotABookError, prepareBook, type IncomingBook, type PreparedBook } from "../library/addBook";
import { buildLibrary, librarySubtitle, parseBookFormat, type LibraryBook, type LibraryCounts } from "../library/catalog";
import { parseProgress, progressKey, type BookProgress } from "../library/progress";
import { sampleBooks } from "../library/samples";
import { cachedShaSet, discardIncomingCopy, readIncomingBytes, writeAddedBook } from "../reader/bookCache";
import { readShelf } from "../reader/shelfWrites";
import { useSync } from "./sync/SyncProvider";
import { SyncChrome } from "./sync/SyncStatusChip";
import { unpairedStatus } from "../sync/controller";
import { highlightFromPayload, noteFromPayload } from "../sync/payload";
import type { OpenConflict } from "../sync/wire";
import { useTheme } from "./ThemeProvider";
import { availableReleaseOf } from "../updater/controller";
import { useUpdater } from "../updater/UpdaterProvider";
import { UpdateBanner } from "./UpdateBanner";
import { UpdateSheet } from "./UpdateSheet";
import { tokens } from "./tokens";

type FormatFilter = "all" | "pdf" | "epub" | "markdown";

export function LibraryScreen({
  onOpenBook,
  onOpenConflict,
  onOpenSearch,
  onOpenWords,
  onOpenSettings,
  downloadingId,
  incoming,
  onIncomingHandled,
}: {
  onOpenBook: (book: LibraryBook) => void;
  onOpenConflict?: (conflict: OpenConflict, book: LibraryBook) => void;
  onOpenSearch?: (books: readonly LibraryBook[]) => void;
  onOpenWords?: (books: readonly LibraryBook[]) => void;
  onOpenSettings?: (books: readonly LibraryBook[]) => void;
  downloadingId?: string | null;
  /** A file shared to Reader or opened in it. It is added, then opened. */
  incoming?: IncomingBook | null;
  onIncomingHandled?: () => void;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const updater = useUpdater();
  const insets = useSafeAreaInsets();
  const status = sync?.status ?? unpairedStatus;
  const [books, setBooks] = useState<LibraryBook[]>([]);
  const [refreshing, setRefreshing] = useState(false);
  const [adding, setAdding] = useState(false);
  const [formatFilter, setFormatFilter] = useState<FormatFilter>("all");
  const [updatesOpen, setUpdatesOpen] = useState(false);
  const [notice, setNotice] = useState<{ text: string; error: boolean; open?: LibraryBook } | null>(null);

  const computeBooks = useCallback(async (): Promise<LibraryBook[]> => {
    const remote = sync?.books ?? [];
    const fingerprints = new Set<string>([
      ...sampleBooks.map((sample) => sample.fingerprint),
      ...remote.map((item) => item.bookId),
    ]);
    const counts: Record<string, LibraryCounts> = {};
    const progress: Record<string, BookProgress | null> = {};
    for (const id of fingerprints) {
      const shelf = await readShelf(id);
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
      progress[id] = parseProgress(await AsyncStorage.getItem(progressKey(id)));
    }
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
      cachedSha: cached,
      uploads: sync?.uploads,
    });
  }, [status.pausedBookIds, sync]);

  useEffect(() => {
    let cancelled = false;
    void computeBooks().then((next) => {
      if (!cancelled) setBooks(next);
    });
    return () => {
      cancelled = true;
    };
  }, [computeBooks]);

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
        const known = books.find((book) => book.sha256 === prepared.sha256);
        if (!known?.cached) await writeAddedBook(prepared.sha256, prepared.format, bytes);
        discardIncomingCopy(file.uri);
        if (known) {
          const target = known.cached ? known : { ...known, cached: true };
          if (openAfter) onOpenBook(target);
          else setNotice({ text: "Already in your library", error: false, open: target });
          return;
        }
        const { bookId, existing } = await sync.importBook(prepared);
        const added = addedBook(prepared, bookId, existing ? null : "queued");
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
      type: ["application/pdf", "application/epub+zip", "text/markdown", "text/x-markdown", "text/plain"],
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

  const availableFormats = useMemo(() => new Set(books.map((b) => b.format)), [books]);
  const visibleBooks = useMemo(
    () => (formatFilter === "all" ? books : books.filter((b) => b.format === formatFilter)),
    [books, formatFilter],
  );

  const emptyCaption = books.every((book) => book.source === "sample")
    ? "Your books will appear here after the first sync."
    : null;

  return (
    <View style={[styles.screen, { backgroundColor: palette.canvas }]} testID="library-screen">
      <View style={[styles.header, { borderBottomColor: palette.line }]}>
        <Text style={[styles.title, { color: palette.ink }]}>Library</Text>
        <Pressable
          testID="library-add-book"
          accessibilityRole="button"
          accessibilityLabel="Add book"
          accessibilityHint="Choose a PDF, EPUB, or Markdown file on this phone"
          accessibilityState={{ busy: adding, disabled: adding }}
          disabled={adding}
          onPress={() => void pickBook()}
          hitSlop={8}
          style={({ pressed }) => [styles.addButton, pressed && styles.pressed]}
        >
          {adding ? <ActivityIndicator color={palette.accent} /> : <Text style={[styles.addLabel, { color: palette.accent }]}>+</Text>}
        </Pressable>
        {onOpenWords ? (
          <Pressable
            testID="library-words"
            accessibilityRole="button"
            accessibilityLabel="All saved words"
            onPress={() => onOpenWords(books)}
            style={styles.headerAction}
          >
            <Text style={[styles.headerActionLabel, { color: palette.ink }]}>Words</Text>
          </Pressable>
        ) : null}
        {onOpenSettings ? (
          <Pressable
            testID="library-settings"
            accessibilityRole="button"
            accessibilityLabel="Settings"
            onPress={() => onOpenSettings(books)}
            style={styles.headerIconBtn}
          >
            <Text style={[styles.headerIcon, { color: palette.ink }]}>⚙</Text>
          </Pressable>
        ) : null}
        <SyncChrome
          status={status}
          conflicts={sync?.conflicts ?? []}
          pairingError={sync?.pairingError}
          onCheckAgain={() => {
            void sync?.recheckStorage();
          }}
          onRetry={() => {
            void sync?.retryNow();
          }}
          onSyncNow={() => {
            void sync?.syncNow();
          }}
          onPair={(url) => {
            void sync?.pair(url);
          }}
          onUnpair={() => {
            void sync?.unpair();
          }}
          onOpenConflict={(conflict) => {
            const book = books.find((item) => item.id === conflict.bookId || item.fingerprint === conflict.bookId);
            if (book) onOpenConflict?.(conflict, book);
          }}
          updateSummary={updater?.currentBuild.version}
          updateAvailable={updater ? availableReleaseOf(updater.state) !== null : false}
          onOpenUpdates={
            updater
              ? () => {
                  setUpdatesOpen(true);
                  if (updater.state.kind === "idle") {
                    void updater.checkForUpdates(true);
                  }
                }
              : undefined
          }
        />
      </View>

      {updater?.shouldShowBanner ? (
        <UpdateBanner
          state={updater.state}
          onOpen={() => setUpdatesOpen(true)}
          onDismiss={() => updater.dismissBanner()}
        />
      ) : null}
      {onOpenSearch ? (
        <Pressable
          testID="library-search"
          onPress={() => onOpenSearch(books)}
          accessibilityRole="search"
          accessibilityLabel="Search highlights, notes and words"
          style={styles.searchWrap}
        >
          <View style={[styles.searchField, { backgroundColor: palette.subtle }]}>
            <Text style={[styles.searchPlaceholder, { color: palette.muted }]} numberOfLines={1}>
              Search highlights, notes and words
            </Text>
          </View>
        </Pressable>
      ) : null}

      {availableFormats.size > 1 ? (
        <View style={styles.filterStrip}>
          {(
            [
              { id: "all", label: "All" },
              { id: "pdf", label: "PDF" },
              { id: "epub", label: "EPUB" },
              ...(availableFormats.has("markdown") ? [{ id: "markdown" as const, label: "Markdown" }] : []),
            ] as const
          ).map((chip) => {
            const active = formatFilter === chip.id;
            return (
              <Pressable
                key={chip.id}
                testID={`library-filter-${chip.id}`}
                accessibilityRole="button"
                accessibilityState={{ selected: active }}
                onPress={() => setFormatFilter(chip.id)}
                style={[
                  styles.filterChip,
                  {
                    backgroundColor: active ? palette.ink : palette.paper,
                    borderColor: active ? palette.ink : palette.line,
                  },
                ]}
              >
                <Text style={[styles.filterLabel, { color: active ? palette.paper : palette.ink }]}>
                  {chip.label}
                </Text>
              </Pressable>
            );
          })}
        </View>
      ) : null}

      <ScrollView
        testID="library-list"
        contentContainerStyle={[styles.list, { paddingBottom: Math.max(insets.bottom, 16) }]}
        refreshControl={<RefreshControl refreshing={refreshing} onRefresh={() => void onRefresh()} />}
      >
        {notice ? (
          <View style={styles.noticeRow}>
            <Text
              testID="library-notice"
              accessibilityLiveRegion="polite"
              style={[
                styles.notice,
                styles.noticeText,
                { color: notice.error ? palette.statusError : palette.ink },
              ]}
            >
              {notice.text}
            </Text>
            {notice.open ? (
              <Pressable
                testID="library-notice-open"
                accessibilityRole="button"
                accessibilityLabel={`Open ${notice.open.title}`}
                onPress={() => {
                  const book = notice.open;
                  setNotice(null);
                  if (book) onOpenBook(book);
                }}
                style={styles.retry}
              >
                <Text style={[styles.retryLabel, { color: palette.accent }]}>Open</Text>
              </Pressable>
            ) : null}
          </View>
        ) : null}
        {!sync?.isPaired && books.some((book) => book.upload) ? (
          <Text testID="library-pair-banner" style={[styles.notice, { color: palette.ink }]}>
            Pair with your Mac to back up this book
          </Text>
        ) : null}
        {emptyCaption ? <Text style={[styles.empty, { color: palette.inkSecondary }]}>{emptyCaption}</Text> : null}
        {visibleBooks.map((book) => {
          const downloading = downloadingId === book.id;
          const ratio = book.progress ?? 0;
          const formatTag = book.format === "markdown" ? "MD" : book.format.toUpperCase();
          return (
            <Pressable
              key={book.id}
              testID={book.testID ?? `library-book-${book.id}`}
              onPress={() => onOpenBook(book)}
              style={[styles.row, { borderBottomColor: palette.line }]}
            >
              <View style={[styles.cover, { backgroundColor: palette.subtle, borderColor: palette.line }]}>
                <Text style={[styles.coverBadge, { color: palette.inkSecondary }]}>{formatTag}</Text>
              </View>
              <View style={styles.meta}>
                <Text style={[styles.heading, { color: palette.ink }]} numberOfLines={2} ellipsizeMode="tail">
                  {book.title}
                </Text>
                <Text
                  style={[
                    styles.caption,
                    { color: book.upload === "paused" ? palette.statusError : palette.inkSecondary },
                  ]}
                >
                  {librarySubtitle(book)}
                </Text>
                {book.waitingForSpace ? (
                  <Text style={[styles.badge, { color: palette.statusError }]}>
                    {tokens.syncStatus.storageFull.badge}
                  </Text>
                ) : null}
                {book.cached && book.progress !== null ? (
                  <View style={[styles.track, { backgroundColor: palette.subtle }]}>
                    <View
                      style={[
                        styles.fill,
                        { width: `${Math.round(ratio * 100)}%`, backgroundColor: palette.accent },
                      ]}
                    />
                  </View>
                ) : null}
                {downloading || book.upload === "uploading" ? (
                  <ActivityIndicator style={styles.spinner} color={palette.accent} />
                ) : null}
                {book.upload === "failed" ? (
                  <Pressable
                    testID={`library-retry-${book.id}`}
                    accessibilityRole="button"
                    accessibilityLabel={`Retry uploading ${book.title}`}
                    onPress={() => void sync?.retryNow()}
                    hitSlop={8}
                    style={styles.retry}
                  >
                    <Text style={[styles.retryLabel, { color: palette.accent }]}>Retry upload</Text>
                  </Pressable>
                ) : null}
              </View>
            </Pressable>
          );
        })}
        {updater ? (
          <Pressable
            testID="library-updates-footer"
            accessibilityRole="button"
            accessibilityLabel="Check for updates"
            onPress={() => {
              setUpdatesOpen(true);
              if (updater.state.kind === "idle") {
                void updater.checkForUpdates(true);
              }
            }}
            style={styles.updatesFooter}
          >
            <Text style={[styles.updatesFooterText, { color: palette.accent }]}>
              Reader {updater.currentBuild.version} · Check for updates
            </Text>
          </Pressable>
        ) : null}
      </ScrollView>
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

/** The library row for a book just added here, before the list rebuilds. */
function addedBook(prepared: PreparedBook, bookId: string, upload: LibraryBook["upload"]): LibraryBook {
  return {
    id: bookId,
    title: prepared.title,
    format: prepared.format,
    fingerprint: bookId.startsWith("sha256:") ? bookId : `sha256:${prepared.sha256}`,
    sha256: prepared.sha256,
    size: prepared.size,
    docId: prepared.docId,
    filename: prepared.filename,
    source: "synced",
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
  screen: { flex: 1 },
  header: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    gap: 4,
    paddingHorizontal: 14,
    paddingTop: tokens.space[2],
    paddingBottom: tokens.space[2],
    borderBottomWidth: 1,
  },
  title: {
    fontSize: tokens.type.title.size,
    fontWeight: tokens.type.title.weight,
    lineHeight: tokens.type.title.lineHeight,
    flex: 1,
  },
  headerAction: {
    minHeight: tokens.touchTarget,
    justifyContent: "center",
    paddingHorizontal: 8,
  },
  headerActionLabel: { fontSize: 14, fontWeight: "600" },
  headerIconBtn: {
    minWidth: tokens.touchTarget,
    minHeight: tokens.touchTarget,
    alignItems: "center",
    justifyContent: "center",
  },
  headerIcon: { fontSize: 19 },
  searchWrap: { minHeight: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 14, paddingVertical: 4 },
  searchField: { minHeight: 38, borderRadius: 10, paddingHorizontal: 12, justifyContent: "center" },
  searchPlaceholder: { fontSize: 16 },
  filterStrip: { flexDirection: "row", gap: 6, paddingHorizontal: 14, paddingBottom: 8 },
  filterChip: {
    minHeight: 32,
    paddingHorizontal: 12,
    borderRadius: tokens.radius.chip,
    borderWidth: 1,
    justifyContent: "center",
  },
  filterLabel: { fontSize: 12, fontWeight: "600" },
  list: { paddingBottom: tokens.space[4] },
  addButton: {
    minWidth: tokens.touchTarget,
    minHeight: tokens.touchTarget,
    paddingHorizontal: tokens.space[2],
    alignItems: "center",
    justifyContent: "center",
  },
  addLabel: { fontSize: 28, lineHeight: 32, fontWeight: "400" },
  pressed: { opacity: 0.5 },
  notice: {
    fontSize: tokens.type.caption.size,
    lineHeight: tokens.type.caption.lineHeight,
    paddingHorizontal: 14,
    paddingTop: tokens.space[3],
  },
  noticeRow: { flexDirection: "row", alignItems: "center", gap: tokens.space[2], paddingRight: 14, paddingTop: tokens.space[2] },
  noticeText: { flexShrink: 1, paddingTop: 0 },
  retry: { minHeight: tokens.touchTarget, justifyContent: "center", alignSelf: "flex-start" },
  retryLabel: { fontSize: 13, fontWeight: "600" },
  empty: {
    fontSize: tokens.type.caption.size,
    lineHeight: tokens.type.caption.lineHeight,
    paddingHorizontal: 14,
    paddingTop: tokens.space[3],
  },
  row: {
    flexDirection: "row",
    gap: 12,
    paddingHorizontal: 14,
    paddingVertical: 12,
    borderBottomWidth: 1,
    minHeight: tokens.touchTarget,
  },
  cover: {
    width: 44,
    height: 60,
    borderRadius: 4,
    borderWidth: 1,
    alignItems: "center",
    justifyContent: "center",
  },
  coverBadge: { fontSize: 10, fontWeight: "700", letterSpacing: 0.5 },
  meta: { flex: 1, minWidth: 0 },
  heading: {
    fontSize: 15,
    fontWeight: "600",
  },
  caption: {
    fontSize: 12,
    marginTop: 4,
    fontVariant: ["tabular-nums"],
  },
  badge: { fontSize: 12, marginTop: 4, fontWeight: "600" },
  track: { height: 3, borderRadius: 2, marginTop: 6, overflow: "hidden" },
  fill: { height: 3, borderRadius: 2 },
  spinner: { marginTop: 8, alignSelf: "flex-start" },
  updatesFooter: {
    minHeight: tokens.touchTarget,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 14,
    paddingTop: tokens.space[3],
  },
  updatesFooterText: {
    color: tokens.muted,
    fontSize: 12,
  },
});
