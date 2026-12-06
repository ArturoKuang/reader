import { useCallback, useEffect, useRef, useState } from "react";
import { StyleSheet, Text, View } from "react-native";
import { readAssetBase64 } from "../reader/installViewer";
import { epubModule, pdfModule } from "../reader/samples";
import { isBookCached, readCachedBookBase64, writeCachedBook } from "../reader/bookCache";
import { useSync } from "../sync/SyncProvider";
import type { LibraryBook } from "../library/catalog";
import { BookReader } from "./BookReader";
import { LibraryScreen } from "./LibraryScreen";
import { NotebookScreen } from "./NotebookScreen";
import { SearchScreen } from "./SearchScreen";
import { backFrom, libraryRoute, notebookRoute, readerRoute, searchRoute, type AppRoute, type JumpTo } from "./navigation";
import { tokens } from "./tokens";

export function AppShell() {
  const sync = useSync();
  const syncRef = useRef(sync);
  const [route, setRoute] = useState<AppRoute>(libraryRoute);
  const [downloadingId, setDownloadingId] = useState<string | null>(null);
  const [downloadError, setDownloadError] = useState<string | null>(null);

  useEffect(() => {
    syncRef.current = sync;
  }, [sync]);

  const loadBase64 = useCallback(async (book: LibraryBook): Promise<string> => {
    if (book.source !== "synced") {
      return readAssetBase64(book.format === "pdf" ? pdfModule : epubModule);
    }
    const cached = await readCachedBookBase64(book.sha256, book.format);
    if (cached) return cached;
    const controller = syncRef.current;
    if (!controller) throw new Error("Pair this phone to download books from your Mac mini.");
    const downloaded = await controller.downloadBook(book.id);
    await writeCachedBook(downloaded.sha256, book.format, downloaded.bytes);
    const written = await readCachedBookBase64(downloaded.sha256, book.format);
    if (!written) throw new Error("The downloaded book could not be saved.");
    return written;
  }, []);

  // Stable across sync-controller identity changes; only changes when the open book route does.
  const loadOpenBookBase64 = useCallback(() => {
    if (route.name !== "reader") return Promise.reject(new Error("No book is open."));
    return loadBase64(route.book);
  }, [loadBase64, route]);

  async function openBook(book: LibraryBook, jumpTo?: JumpTo) {
    setDownloadError(null);
    if (book.source === "synced" && !book.cached && !isBookCached(book.sha256, book.format)) {
      setDownloadingId(book.id);
      try {
        if (!sync) throw new Error("Pair this phone to download books from your Mac mini.");
        const downloaded = await sync.downloadBook(book.id);
        await writeCachedBook(downloaded.sha256, book.format, downloaded.bytes);
        setRoute(readerRoute({ ...book, cached: true, size: downloaded.size }, jumpTo));
      } catch (cause) {
        setDownloadError(cause instanceof Error ? cause.message : String(cause));
      } finally {
        setDownloadingId(null);
      }
      return;
    }
    setRoute(readerRoute(book, jumpTo));
  }

  return (
    <View style={styles.root}>
      {downloadError && route.name === "library" ? <Text style={styles.error}>{downloadError}</Text> : null}
      {route.name === "library" ? (
        <LibraryScreen
          downloadingId={downloadingId}
          onOpenBook={(book) => {
            void openBook(book);
          }}
          onOpenConflict={(_conflict, book) => setRoute(notebookRoute(book))}
          onOpenSearch={(books) => {
            setDownloadError(null);
            setRoute(searchRoute(books));
          }}
        />
      ) : null}
      {route.name === "search" ? (
        <SearchScreen
          books={route.books}
          downloadingId={downloadingId}
          error={downloadError}
          onCancel={() => setRoute(libraryRoute)}
          onOpen={(book, entry) => {
            void openBook(book, entry.jumpTo);
          }}
        />
      ) : null}
      {route.name === "reader" ? (
        <BookReader
          key={route.book.id + (route.jumpTo?.highlightId ?? "")}
          book={route.book}
          jumpTo={route.jumpTo}
          loadBase64={loadOpenBookBase64}
          onBack={() => setRoute(libraryRoute)}
          onOpenNotebook={() => setRoute(notebookRoute(route.book))}
        />
      ) : null}
      {route.name === "notebook" ? (
        <NotebookScreen
          book={route.book}
          onBack={() => setRoute(backFrom(route))}
          onJump={(jumpTo) => setRoute(readerRoute(route.book, jumpTo))}
        />
      ) : null}
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: tokens.canvas },
  error: { color: "#EB5757", paddingHorizontal: 14, paddingTop: 8 },
});
