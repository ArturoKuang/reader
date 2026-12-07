import { useCallback, useEffect, useState } from "react";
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
import { buildLibrary, librarySubtitle, type LibraryBook, type LibraryCounts } from "../library/catalog";
import { parseProgress, progressKey, type BookProgress } from "../library/progress";
import { sampleBooks } from "../library/samples";
import { cachedShaSet, discardIncomingCopy, readIncomingBytes, writeAddedBook } from "../reader/bookCache";
import { readShelf } from "../reader/shelfWrites";
import { useSync } from "../sync/SyncProvider";
import { SyncChrome } from "../sync/SyncStatusChip";
import { unpairedStatus } from "../sync/controller";
import { highlightFromPayload, noteFromPayload } from "../sync/payload";
import type { OpenConflict } from "../sync/wire";
import { tokens } from "./tokens";

export function LibraryScreen({
  onOpenBook,
  onOpenConflict,
  onOpenSearch,
  downloadingId,
  incoming,
  onIncomingHandled,
}: {
  onOpenBook: (book: LibraryBook) => void;
  onOpenConflict?: (conflict: OpenConflict, book: LibraryBook) => void;
  onOpenSearch?: (books: readonly LibraryBook[]) => void;
  downloadingId?: string | null;
  /** A file shared to Reader or opened in it. It is added, then opened. */
  incoming?: IncomingBook | null;
  onIncomingHandled?: () => void;
}) {
  const sync = useSync();
  const insets = useSafeAreaInsets();
  const status = sync?.status ?? unpairedStatus;
  const [books, setBooks] = useState<LibraryBook[]>([]);
  const [refreshing, setRefreshing] = useState(false);
  const [adding, setAdding] = useState(false);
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
      ...remote.map((item) => ({
        sha256: item.sha256,
        format: item.format.toLowerCase() === "epub" ? ("epub" as const) : ("pdf" as const),
      })),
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
    // Only the newest build may land: an older one can finish later and show stale upload states.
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
          setNotice({ text: "Already in your library", error: false, open: known });
          return;
        }
        const { bookId, existing } = await sync.importBook(prepared);
        const added = addedBook(prepared, bookId, existing ? null : "queued");
        if (existing) setNotice({ text: "Already in your library", error: false, open: added });
        else if (openAfter) onOpenBook(added);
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

  useEffect(() => {
    if (!incoming || !sync) return;
    const task = setTimeout(() => {
      onIncomingHandled?.();
      void addBook(incoming, true);
    }, 0);
    return () => clearTimeout(task);
  }, [addBook, incoming, onIncomingHandled, sync]);

  async function pickBook() {
    const result = await DocumentPicker.getDocumentAsync({
      type: ["application/pdf", "application/epub+zip"],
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

  const emptyCaption = books.every((book) => book.source === "sample")
    ? "Your books will appear here after the first sync."
    : null;

  return (
    <View style={styles.screen} testID="library-screen">
      <View style={styles.header}>
        <Text style={styles.title}>Library</Text>
        <Pressable
          testID="library-add-book"
          accessibilityRole="button"
          accessibilityLabel="Add book"
          accessibilityHint="Choose a PDF or EPUB on this phone"
          accessibilityState={{ busy: adding, disabled: adding }}
          disabled={adding}
          onPress={() => void pickBook()}
          hitSlop={8}
          style={({ pressed }) => [styles.addButton, pressed && styles.pressed]}
        >
          {adding ? <ActivityIndicator /> : <Text style={styles.addLabel}>+</Text>}
        </Pressable>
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
        />
      </View>
      {onOpenSearch ? (
        <Pressable
          testID="library-search"
          onPress={() => onOpenSearch(books)}
          accessibilityRole="search"
          accessibilityLabel="Search highlights, notes and words"
          style={styles.searchWrap}
        >
          <View style={styles.searchField}>
            <Text style={styles.searchPlaceholder} numberOfLines={1}>
              Search highlights, notes and words
            </Text>
          </View>
        </Pressable>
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
              style={[styles.notice, styles.noticeText, notice.error && styles.noticeError]}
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
                <Text style={styles.retryLabel}>Open</Text>
              </Pressable>
            ) : null}
          </View>
        ) : null}
        {!sync?.isPaired && books.some((book) => book.upload) ? (
          <Text testID="library-pair-banner" style={styles.notice}>
            Pair with your Mac to back up this book
          </Text>
        ) : null}
        {emptyCaption ? <Text style={styles.empty}>{emptyCaption}</Text> : null}
        {books.map((book) => {
          const downloading = downloadingId === book.id;
          const ratio = book.progress ?? 0;
          return (
            <Pressable
              key={book.id}
              testID={book.testID ?? `library-book-${book.id}`}
              onPress={() => onOpenBook(book)}
              style={styles.row}
            >
              <View style={styles.cover} />
              <View style={styles.meta}>
                <Text style={styles.heading} numberOfLines={2} ellipsizeMode="tail">{book.title}</Text>
                <Text style={[styles.caption, book.upload === "paused" && styles.noticeError]}>{librarySubtitle(book)}</Text>
                {book.waitingForSpace ? (
                  <Text style={styles.badge}>{tokens.syncStatus.storageFull.badge}</Text>
                ) : null}
                {book.cached && book.progress !== null ? (
                  <View style={styles.track}>
                    <View style={[styles.fill, { width: `${Math.round(ratio * 100)}%` }]} />
                  </View>
                ) : null}
                {downloading || book.upload === "uploading" ? <ActivityIndicator style={styles.spinner} /> : null}
                {book.upload === "failed" ? (
                  <Pressable
                    testID={`library-retry-${book.id}`}
                    accessibilityRole="button"
                    accessibilityLabel={`Retry uploading ${book.title}`}
                    onPress={() => void sync?.retryNow()}
                    hitSlop={8}
                    style={styles.retry}
                  >
                    <Text style={styles.retryLabel}>Retry upload</Text>
                  </Pressable>
                ) : null}
              </View>
            </Pressable>
          );
        })}
      </ScrollView>
    </View>
  );
}

/** The library row for a book just added here, before the list rebuilds. */
function addedBook(prepared: PreparedBook, bookId: string, upload: LibraryBook["upload"]): LibraryBook {
  return {
    id: bookId,
    title: prepared.title,
    format: prepared.format,
    fingerprint: `sha256:${prepared.sha256}`,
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
  screen: { flex: 1, backgroundColor: tokens.canvas },
  header: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    gap: tokens.space[2],
    paddingHorizontal: 14,
    paddingTop: tokens.space[2],
    paddingBottom: tokens.space[2],
    borderBottomWidth: 1,
    borderBottomColor: tokens.line,
  },
  title: {
    color: tokens.ink,
    fontSize: tokens.type.title.size,
    fontWeight: tokens.type.title.weight,
    lineHeight: tokens.type.title.lineHeight,
    flex: 1,
  },
  searchWrap: { minHeight: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 14, paddingVertical: 4 },
  searchField: { minHeight: 36, borderRadius: 10, paddingHorizontal: 12, justifyContent: "center", backgroundColor: tokens.line },
  searchPlaceholder: { color: "#8E8E93", fontSize: 16 },
  list: { paddingBottom: tokens.space[4] },
  addButton: {
    minWidth: tokens.touchTarget,
    minHeight: tokens.touchTarget,
    paddingHorizontal: tokens.space[2],
    alignItems: "center",
    justifyContent: "center",
  },
  addLabel: { color: tokens.accent, fontSize: 28, lineHeight: 32, fontWeight: "400" },
  pressed: { opacity: 0.5 },
  notice: {
    color: tokens.ink,
    fontSize: tokens.type.caption.size,
    lineHeight: tokens.type.caption.lineHeight,
    paddingHorizontal: 14,
    paddingTop: tokens.space[3],
  },
  noticeError: { color: tokens.syncStatus.error.dot },
  noticeRow: { flexDirection: "row", alignItems: "center", gap: tokens.space[2], paddingRight: 14, paddingTop: tokens.space[2] },
  noticeText: { flexShrink: 1, paddingTop: 0 },
  retry: { minHeight: tokens.touchTarget, justifyContent: "center", alignSelf: "flex-start" },
  retryLabel: { color: tokens.accent, fontSize: 13, fontWeight: "600" },
  empty: {
    color: "#636366",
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
    borderBottomColor: tokens.line,
    minHeight: tokens.touchTarget,
  },
  cover: {
    width: 44,
    height: 60,
    borderRadius: 4,
    backgroundColor: tokens.line,
  },
  meta: { flex: 1, minWidth: 0 },
  heading: {
    color: tokens.ink,
    fontSize: 15,
    fontWeight: "600",
  },
  caption: {
    color: "#636366",
    fontSize: 12,
    marginTop: 4,
  },
  badge: { color: tokens.syncStatus.storageFull.dot, fontSize: 12, marginTop: 4, fontWeight: "600" },
  track: { height: 3, borderRadius: 2, backgroundColor: tokens.line, marginTop: 6, overflow: "hidden" },
  fill: { height: 3, borderRadius: 2, backgroundColor: tokens.accent },
  spinner: { marginTop: 8, alignSelf: "flex-start" },
});
