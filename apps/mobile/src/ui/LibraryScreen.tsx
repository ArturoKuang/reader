import { Icon } from "./Icon";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  Pressable,
  RefreshControl,
  FlatList,
  ScrollView,
  StyleSheet,
  useWindowDimensions,
  Text,
  View,
} from "react-native";
import AsyncStorage from "@react-native-async-storage/async-storage";
import * as DocumentPicker from "expo-document-picker";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { NotABookError, prepareBook, type IncomingBook, type PreparedBook } from "../library/addBook";
import { bookFormatLabel, buildLibrary, librarySubtitle, parseBookFormat, type LibraryBook, type LibraryCounts } from "../library/catalog";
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
import { BookCover } from "./BookCover";
import { FolioTicks, PaperAction, ReaderMark, layout, typeRamp } from "./Paper";
import { tokens } from "./tokens";

type FormatFilter = "all" | LibraryBook["format"];

export function LibraryScreen({
  onOpenBook,
  onBooksChange,
  onOpenConflict,
  onOpenSearch,
  onOpenWords,
  onOpenSettings,
  downloadingId,
  incoming,
  onIncomingHandled,
}: {
  onOpenBook: (book: LibraryBook) => void;
  onBooksChange?: (books: readonly LibraryBook[]) => void;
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

  const availableFormats = useMemo(() => new Set(books.map((b) => b.format)), [books]);
  const { width, fontScale } = useWindowDimensions();
  const compact = width / fontScale < 372 || availableFormats.size === 4;
  const visibleBooks = useMemo(
    () => (formatFilter === "all" ? books : books.filter((b) => b.format === formatFilter)),
    [books, formatFilter],
  );

  const recent = visibleBooks.reduce<LibraryBook | undefined>((latest, b) =>
    b.cached && b.progress !== 1 && b.lastReadAt > (latest?.lastReadAt ?? 0) ? b : latest, undefined);

  return (
    <View style={[styles.screen, { backgroundColor: palette.paper }]} testID="library-screen">
      <View style={styles.column}>
        <View style={styles.header}>
          <View style={styles.masthead}>
            <ReaderMark />
            <Text accessibilityRole="header" style={[typeRamp.display, { color: palette.ink }]}>Library</Text>
          </View>
          <View style={styles.actions}>
            {onOpenWords ? (
              <PaperAction
                label="Words"
                testID="library-words"
                accessibilityLabel="All saved words"
                onPress={() => onOpenWords(books)}
              />
            ) : null}
            {onOpenSettings ? (
              <PaperAction
                testID="library-settings"
                label="Settings"
                icon="settings"
                iconOnly
                onPress={() => onOpenSettings(books)}
              />
            ) : null}
          </View>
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
            style={({ pressed }) => [styles.search, { backgroundColor: palette.subtle, opacity: pressed ? 0.72 : 1 }]}
          >
            <Icon name="search" size={18} color={palette.muted} />
            <Text style={[styles.searchLabel, { color: palette.muted }]} numberOfLines={1}>
              Search highlights, notes and words
            </Text>
          </Pressable>
        ) : null}

        <View style={[styles.filterStrip, { borderColor: palette.line }]}>
          <ScrollView horizontal style={{ flex: 1 }} showsHorizontalScrollIndicator={false} contentContainerStyle={{ gap: availableFormats.size === 4 ? 1 : width / fontScale < 400 ? 6 : 10 }}>
            {availableFormats.size > 1 ? (["all", "pdf", "epub", "markdown", "html"] as const).map((format) => {
              if (format !== "all" && !availableFormats.has(format)) return null;
              const active = formatFilter === format;
              const label = format === "all" ? "All" : format === "markdown" && !compact ? "Markdown" : bookFormatLabel(format);
              return (
                <Pressable
                  key={format}
                  testID={`library-filter-${format}`}
                  accessibilityLabel={format === "markdown" ? "Markdown" : label}
                  accessibilityRole="button"
                  accessibilityState={{ selected: active }}
                  onPress={() => setFormatFilter(format)}
                  style={styles.format}
                >
                  <Text style={[typeRamp.label, { color: active ? palette.ink : palette.muted }]}>{label}</Text>
                  {active ? <View style={[styles.rule, { backgroundColor: palette.rust }]} /> : null}
                </Pressable>
              );
            }) : null}
          </ScrollView>
          <Pressable
            testID="library-add-book"
            accessibilityRole="button"
            accessibilityLabel="Add book"
            accessibilityHint="Choose a PDF, EPUB, Markdown, or HTML file on this phone"
            accessibilityState={{ busy: adding, disabled: adding }}
            disabled={adding}
            onPress={() => void pickBook()}
            style={({ pressed }) => [styles.addButton, { opacity: pressed ? 0.62 : 1 }]}
          >
            {adding ? <ActivityIndicator color={palette.accent} /> : <Icon name="add" color={palette.accent} size={18} />}
            <Text style={[typeRamp.label, { color: palette.accent }]}>Add book</Text>
          </Pressable>
        </View>

        <FlatList
          testID="library-list"
          key={formatFilter}
          data={visibleBooks}
          keyExtractor={(book) => book.id}
          initialNumToRender={9}
          windowSize={5}
          contentContainerStyle={styles.list}
          refreshControl={<RefreshControl refreshing={refreshing} onRefresh={() => void onRefresh()} />}
          ListHeaderComponent={<>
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
          </>}
          renderItem={({ item: book }) => {
            const downloading = downloadingId === book.id;
            const resume = book === recent;
            const subtitle = librarySubtitle(book);
            const metadata = book.source === "sample" && book.progress === null && !book.highlightCount && !book.noteCount
              ? "Sample · " + bookFormatLabel(book.format) : subtitle;
            return (
              <Pressable
                key={book.id}
                testID={book.testID ?? `library-book-${book.id}`}
                onPress={() => onOpenBook(book)}
                accessibilityRole="button"
                style={({ pressed }) => [styles.row, { borderBottomColor: palette.line,
                  backgroundColor: pressed ? palette.subtle : palette.paper }]}
              >
                <BookCover book={book} />
                <View style={styles.meta}>
                  {resume && <Text style={[typeRamp.kicker, { color: palette.rust }]}>Continue reading</Text>}
                  <Text style={[typeRamp.title, { color: palette.ink }]} numberOfLines={2} ellipsizeMode="tail">
                    {book.title}
                  </Text>
                  <Text style={[styles.caption, { color: book.upload === "paused" ? palette.statusError : palette.inkSecondary }]}>
                    {metadata}
                  </Text>
                  {book.waitingForSpace ? (
                    <Text style={[styles.badge, { color: palette.statusError }]}>
                      {tokens.syncStatus.storageFull.badge}
                    </Text>
                  ) : null}
                  {book.cached && book.progress !== null ? <FolioTicks progress={book.progress} /> : null}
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
          }}
        />
        <View style={[styles.footer, { borderTopColor: palette.line, paddingBottom: Math.max(insets.bottom, 6) }]}>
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
                Reader {updater.currentBuild.version} · Updates
              </Text>
            </Pressable>
          ) : null}
        </View>
      </View>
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
  column: { flex: 1, width: "100%", maxWidth: layout.maxWidth },
  header: {
    paddingLeft: layout.gutter, paddingRight: 12, paddingTop: 10, paddingBottom: 14,
    flexDirection: "row", alignItems: "center", justifyContent: "space-between", flexWrap: "wrap",
  },
  masthead: { flexDirection: "row", alignItems: "center", gap: 10 },
  actions: { marginLeft: "auto", flexDirection: "row", alignItems: "center", gap: 9 },
  search: {
    marginHorizontal: layout.gutter, minHeight: layout.target, borderRadius: 10, paddingHorizontal: 12,
    flexDirection: "row", alignItems: "center", gap: 8,
  },
  searchLabel: { ...typeRamp.body, flex: 1 },
  filterStrip: {
    marginHorizontal: layout.gutter, marginTop: 5, borderBottomWidth: layout.hairline,
    flexDirection: "row", alignItems: "center", gap: 12,
  },
  format: { minWidth: layout.target, minHeight: 48, alignItems: "center", justifyContent: "center" },
  rule: { position: "absolute", height: 2, bottom: 0, width: "100%" },
  addButton: {
    minHeight: layout.target, minWidth: layout.target, flexShrink: 0, flexDirection: "row", alignItems: "center", gap: 4,
  },
  list: { paddingHorizontal: layout.gutter, paddingBottom: layout.inset },
  notice: { ...typeRamp.meta, paddingTop: layout.inset, paddingBottom: layout.gap },
  noticeRow: { flexDirection: "row", alignItems: "center", gap: layout.gap },
  noticeText: { flex: 1 },
  retry: { alignSelf: "flex-start", minHeight: layout.target, justifyContent: "center" },
  retryLabel: typeRamp.label,
  row: {
    flexDirection: "row", alignItems: "center", paddingVertical: 19,
    gap: layout.inset, borderBottomWidth: layout.hairline,
  },
  meta: { flex: 1, gap: 5 },
  caption: { ...typeRamp.meta, fontVariant: ["tabular-nums"] },
  badge: typeRamp.label,
  spinner: { alignSelf: "flex-start" },
  footer: {
    marginHorizontal: layout.gutter, borderTopWidth: layout.hairline, flexDirection: "row",
    alignItems: "center", justifyContent: "space-between", flexWrap: "wrap", paddingTop: 4,
  },
  updatesFooter: { minHeight: layout.target, justifyContent: "center" },
  updatesFooterText: typeRamp.meta,
});
