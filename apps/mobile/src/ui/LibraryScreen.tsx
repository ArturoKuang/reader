import { Icon } from "./Icon";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  Pressable,
  RefreshControl,
  FlatList,
  Platform,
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
import { serif } from "./typography";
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
  const visibleBooks = useMemo(
    () => (formatFilter === "all" ? books : books.filter((b) => b.format === formatFilter)),
    [books, formatFilter],
  );

  const samplesOnly = books.length > 0 && books.every((book) => book.source === "sample");
  const recent = visibleBooks.reduce<LibraryBook | undefined>((latest, b) =>
    b.cached && b.progress !== 1 && b.lastReadAt > (latest?.lastReadAt ?? 0) ? b : latest, undefined);

  return (
    <View style={[styles.screen, { backgroundColor: palette.canvas }]} testID="library-screen">
      <View style={[styles.header, { backgroundColor: palette.paper }]}>
        <Text accessibilityRole="header" style={[styles.title, { color: palette.ink }]}>Library</Text>
        {onOpenWords ? (
          <Pressable
            testID="library-words"
            accessibilityRole="button"
            accessibilityLabel="All saved words"
            onPress={() => onOpenWords(books)}
            style={styles.headerIconBtn}
          >
            <Icon name="words" color={palette.accent} />
            <Text style={[styles.wordsLabel, { color: palette.accent }]}>Words</Text>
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
            <Icon name="settings" />
          </Pressable>
        ) : null}
      </View>
      <View style={[styles.actionRow, { backgroundColor: palette.paper }]}>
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
        <Pressable
          testID="library-add-book"
          accessibilityRole="button"
          accessibilityLabel="Add book"
          accessibilityHint="Choose a PDF, EPUB, Markdown, or HTML file on this phone"
          accessibilityState={{ busy: adding, disabled: adding }}
          disabled={adding}
          onPress={() => void pickBook()}
          style={({ pressed }) => [styles.addButton, { backgroundColor: palette.accent }, pressed && styles.pressed]}
        >
          {adding ? <ActivityIndicator color={palette.accentInk} /> : <><Icon name="add" color={palette.accentInk} size={20} /><Text style={[styles.addLabel, { color: palette.accentInk }]}>Add book</Text></>}
        </Pressable>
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
          style={[styles.searchWrap, { backgroundColor: palette.paper }]}
        >
          <View style={[styles.searchField, { backgroundColor: palette.subtle }]}>
            <Icon name="search" size={19} color={palette.muted} />
            <Text style={[styles.searchPlaceholder, { color: palette.muted }]} numberOfLines={1}>
              Search highlights, notes and words
            </Text>
          </View>
        </Pressable>
      ) : null}

      {availableFormats.size > 1 ? (
        <View style={[styles.filterStrip, { borderColor: palette.line, backgroundColor: palette.paper }]}>
          {(
            [
              { id: "all", label: "All" },
              ...(availableFormats.has("pdf") ? [{ id: "pdf" as const, label: "PDF" }] : []),
              ...(availableFormats.has("epub") ? [{ id: "epub" as const, label: "EPUB" }] : []),
              ...(availableFormats.has("html") ? [{ id: "html" as const, label: "HTML" }] : []),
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
                    borderBottomColor: active ? palette.accent : "transparent",
                  },
                ]}
              >
                <Text style={[styles.filterLabel, { color: active ? palette.accent : palette.inkSecondary }]}>
                  {chip.label}
                </Text>
              </Pressable>
            );
          })}
        </View>
      ) : null}

      <FlatList
        testID="library-list"
        key={formatFilter}
        data={visibleBooks}
        keyExtractor={(book) => book.id}
        initialNumToRender={9}
        windowSize={5}
        contentContainerStyle={[styles.list, { paddingBottom: Math.max(insets.bottom, 16) }]}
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
          {samplesOnly && !recent ? (
            <Text style={[styles.empty, { color: palette.inkSecondary }]}>Try a sample or add a book from your device.</Text>
          ) : null}
        </>}
        renderItem={({ item: book }) => {
          const downloading = downloadingId === book.id;
          const ratio = book.progress ?? 0;
          const formatTag = book.format === "markdown" ? "MD" : book.format.toUpperCase();
          return (
            <Pressable
              key={book.id}
              testID={book.testID ?? `library-book-${book.id}`}
              onPress={() => onOpenBook(book)}
              accessibilityRole="button"
              style={({ pressed }) => [styles.row, { borderBottomColor: palette.line,
                backgroundColor: pressed ? palette.subtle : palette.paper }]}
            >
              <View accessibilityElementsHidden importantForAccessibility="no-hide-descendants"
                style={[styles.cover, { backgroundColor: coverColor(book.sha256) }]}>
                <View style={styles.spine} />
                <Text style={styles.initial}>{Array.from(book.title.trim())[0]}</Text>
                <Text style={styles.coverBadge}>{formatTag}</Text>
              </View>
              <View style={styles.meta}>
                {book === recent && <Text style={[styles.resume, { color: palette.accent }]}>Continue reading</Text>}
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
        }}
        ListFooterComponent={updater ? (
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
        ) : undefined}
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

function coverColor(sha: string) {
  const colors = ["#285963", "#5C4168", "#995133", "#25534B", "#3A506E", "#824450"];
  return colors[(parseInt(sha.slice(0, 2), 16) || 0) % colors.length]!;
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  header: {
    flexDirection: "row",
    alignItems: "center",
    paddingHorizontal: 20,
    paddingTop: 10,
  },
  title: { flex: 1, fontSize: 36, fontFamily: serif, letterSpacing: -1 },
  wordsLabel: { fontWeight: "600", fontSize: 14 },
  actionRow: { flexDirection: "row", justifyContent: "space-between", alignItems: "center",
    flexWrap: "wrap", gap: 8, paddingHorizontal: 20, paddingVertical: 12 },
  headerIconBtn: {
    flexDirection: "row", gap: 6, paddingHorizontal: 6,
    minWidth: tokens.touchTarget,
    minHeight: tokens.touchTarget,
    alignItems: "center",
    justifyContent: "center",
  },
  searchWrap: { paddingHorizontal: 20, paddingBottom: 6 },
  searchField: { minHeight: 46, borderRadius: 12, paddingHorizontal: 12, flexDirection: "row", alignItems: "center", gap: 10 },
  searchPlaceholder: { flex: 1, fontSize: 16 },
  filterStrip: { flexDirection: "row", flexWrap: "wrap", paddingHorizontal: 14, columnGap: 10, borderBottomWidth: 1 },
  filterChip: { minHeight: 46, minWidth: 44, borderBottomWidth: 3, alignItems: "center", justifyContent: "center" },
  filterLabel: { fontSize: 15, fontWeight: "600" },
  list: { paddingBottom: tokens.space[4] },
  addButton: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, paddingHorizontal: 16, gap: 6,
    flexDirection: "row", alignItems: "center", justifyContent: "center", borderRadius: 12 },
  addLabel: { fontSize: 15, fontWeight: "600" },
  pressed: { transform: [{ translateY: 1 }] },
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
  empty: { fontSize: 14, paddingHorizontal: 20, paddingTop: 18 },
  row: { flexDirection: "row", alignItems: "center", gap: 18, paddingHorizontal: 20, paddingVertical: 18,
    borderBottomWidth: StyleSheet.hairlineWidth },
  cover: { width: 64, height: 88, borderRadius: 4, alignItems: "center", justifyContent: "center", paddingLeft: 4 },
  spine: { position: "absolute", left: 4, top: 0, bottom: 0, width: 2, backgroundColor: "rgba(255,255,255,0.25)" },
  initial: { fontSize: 36, color: "#FFF", fontFamily: Platform.OS === "ios" ? "Georgia" : "serif" },
  coverBadge: { fontSize: 10, color: "#FFF", fontWeight: "700", letterSpacing: 1 },
  meta: { flex: 1, minWidth: 0 },
  resume: { fontSize: 12, fontWeight: "700", letterSpacing: 0.8, marginBottom: 5 },
  heading: { fontSize: 21, lineHeight: 27, fontFamily: serif, letterSpacing: -0.4 },
  caption: {
    fontSize: 14,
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
