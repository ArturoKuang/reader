import { useCallback, useEffect, useRef, useState } from "react";
import { BackHandler, Linking, StyleSheet, View } from "react-native";
import type { MarkRecord } from "../contract/types";
import { isBookFileUrl, type IncomingBook } from "../library/addBook";
import { readAssetBase64 } from "../reader/installViewer";
import { readShelf } from "../reader/shelfWrites";
import { loadEarlierNotes } from "../search/loadCorpus";
import type { EarlierNote } from "../shared/relatedNotes";
import { epubModule, gravityModule, pdfModule } from "../reader/samples";
import { isBookCached, readCachedBookBase64, writeCachedBook } from "../reader/bookCache";
import { SyncApiError } from "../sync/transport";
import { useSync } from "./sync/SyncProvider";
import type { LibraryBook } from "../library/catalog";
import { Slide } from "./CardMotion";
import { ReadingPaper } from "./ReadingPaper";
import { BookReader } from "./BookReader";
import { LibraryScreen } from "./LibraryScreen";
import { NotebookScreen } from "./NotebookScreen";
import { HomeTabs } from "./HomeTabs";
import { NotesScreen } from "./NotesScreen";
import { SearchScreen } from "./SearchScreen";
import { WordsBrowserScreen } from "./WordsBrowserScreen";
import { ReviewScreen } from "./ReviewScreen";
import { SettingsScreen } from "./SettingsScreen";
import {
  backFrom,
  backLabel,
  homeRoute,
  homeTab,
  libraryRoute,
  notebookRoute,
  readerRoute,
  reviewBehind,
  reviewRoute,
  settingsRoute,
  wordsRoute,
  type AppRoute,
  type HomeTab,
  type JumpTo,
  type PassageOrigin,
} from "./navigation";

const NOT_READY = "This book is still uploading to your Mac mini. It will be ready after the next sync.";

export function AppShell() {
  const sync = useSync();
  const syncRef = useRef(sync);
  const lastBooksRef = useRef<readonly LibraryBook[]>([]);
  const [books, setBooks] = useState<readonly LibraryBook[]>([]);
  const rememberBooks = useCallback((next: readonly LibraryBook[]) => {
    // Global marks can be followed from a book opened directly from the shelf.
    lastBooksRef.current = next;
    setBooks(next);
  }, []);
  const [route, setRoute] = useState<AppRoute>(libraryRoute);
  const review = reviewBehind(route);
  const [downloadingId, setDownloadingId] = useState<string | null>(null);
  const [downloadError, setDownloadError] = useState<string | null>(null);
  const [incoming, setIncoming] = useState<IncomingBook | null>(null);

  useEffect(() => {
    const take = (url: string | null | undefined) => {
      if (!url || !isBookFileUrl(url)) return;
      setIncoming({ uri: url });
      setRoute(libraryRoute);
    };
    void Linking.getInitialURL().then(take).catch(() => {});
    const subscription = Linking.addEventListener("url", (event) => take(event.url));
    return () => subscription.remove();
  }, []);
  // BookReader owns Back while a draft or a selection is active.
  useEffect(() => {
    if (route.name === "library" || route.name === "reader") return;
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      setRoute(backFrom(route));
      return true;
    });
    return () => subscription.remove();
  }, [route]);

  const clearIncoming = useCallback(() => setIncoming(null), []);

  useEffect(() => {
    syncRef.current = sync;
  }, [sync]);

  const loadBase64 = useCallback(async (book: LibraryBook): Promise<string> => {
    if (book.source === "sample" || book.source === "both") {
      return readAssetBase64(book.format === "markdown" ? gravityModule : book.format === "pdf" ? pdfModule : epubModule);
    }
    const cached = await readCachedBookBase64(book.sha256, book.format);
    if (cached) return cached;
    if (book.source === "local") throw new Error("Add this HTML file again to read it.");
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

  // Other books change rarely while one is open, so their notes are read again only now and then.
  const notesRef = useRef<{ here: string; readAt: number; notes: Promise<EarlierNote[]> } | null>(null);
  const loadNotes = useCallback((here: string) => {
    const controller = syncRef.current;
    if (notesRef.current?.here !== here || Date.now() - notesRef.current.readAt > 30_000) {
      notesRef.current = {
        here,
        readAt: Date.now(),
        notes: loadEarlierNotes(lastBooksRef.current, {
          readShelf,
          ...(controller ? { mergeShelf: controller.mergeShelf, recordsFor: controller.recordsFor } : {}),
        }),
      };
    }
    return notesRef.current.notes;
  }, []);

  async function openBook(book: LibraryBook, jumpTo?: JumpTo, origin?: PassageOrigin) {
    setDownloadError(null);
    if (book.source === "synced" && !book.cached && !isBookCached(book.sha256, book.format)) {
      if (book.notReady) {
        setDownloadError(NOT_READY);
        return;
      }
      setDownloadingId(book.id);
      try {
        if (!sync) throw new Error("Pair this phone to download books from your Mac mini.");
        const downloaded = await sync.downloadBook(book.id);
        await writeCachedBook(downloaded.sha256, book.format, downloaded.bytes);
        // Leaving a list during a download must not navigate away again when it completes.
        setRoute((current) => current === route
          ? readerRoute({ ...book, cached: true, size: downloaded.size }, jumpTo, origin)
          : current);
      } catch (cause) {
        const notReady = cause instanceof SyncApiError && cause.status === 404;
        setDownloadError(notReady ? NOT_READY : cause instanceof Error ? cause.message : String(cause));
      } finally {
        setDownloadingId(null);
      }
      return;
    }
    setRoute(readerRoute(book, jumpTo, origin));
  }

  /** Opens the book an earlier note is in, at its own line. */
  function openNote(note: EarlierNote) {
    const target = books.find((book) => book.fingerprint === note.book);
    if (target) void openBook(target, { highlightId: note.mark }, route.name === "settings" || route.name === "review" ? undefined : route);
  }

  function showTab(tab: HomeTab) {
    setDownloadError(null);
    setRoute(homeRoute(tab));
  }

  const tab = homeTab(route);
  const page = (name: HomeTab) => [StyleSheet.absoluteFill, tab !== name && styles.hidden];

  function handleJumpGlobalMark(mark: MarkRecord) {
    const target = lastBooksRef.current.find(
      (b) => b.fingerprint === mark.bookId || b.id === mark.bookId,
    );
    if (!target) {
      setDownloadError(`Couldn't find “${mark.bookTitle || "book"}” for global mark ${mark.key}.`);
      setRoute(libraryRoute);
      return;
    }
    const locator =
      target.format === "pdf" && typeof mark.page === "number"
        ? ({ format: "pdf", page: mark.page } as const)
        : target.format === "epub" && mark.cfi
          ? ({ format: "epub", cfi: mark.cfi } as const)
          : mark.anchor
            ? ({ format: "markdown", anchor: mark.anchor, progression: mark.scrollFraction } as const)
            : undefined;
    void openBook(target, locator ? { locator } : undefined);
  }

  return (
    <ReadingPaper open={route.name === "reader"}>
      {/* A place keeps its scrolling and its search while another one, or a book, is open. */}
      <View style={[StyleSheet.absoluteFill, !tab && styles.hidden]}>
        <View style={page("library")}>
          <LibraryScreen
            active={tab === "library"}
            downloadingId={downloadingId}
            error={downloadError}
            onBooksChange={rememberBooks}
            incoming={incoming}
            onIncomingHandled={clearIncoming}
            onOpenBook={(book) => {
              void openBook(book);
            }}
            onOpenConflict={(_conflict, book) => setRoute(notebookRoute(book, libraryRoute))}
            onOpenSettings={(shelf) => {
              setDownloadError(null);
              setRoute(settingsRoute(shelf));
            }}
            onOpenReview={(shelf) => {
              setDownloadError(null);
              setRoute(reviewRoute(shelf));
            }}
          />
        </View>
        <View style={page("notes")}>
          <NotesScreen
            books={books}
            active={tab === "notes"}
            error={downloadError}
            onOpen={openNote}
            onOpenWords={() => {
              setDownloadError(null);
              setRoute(wordsRoute(books));
            }}
          />
        </View>
        <View style={page("search")}>
          <SearchScreen
            books={books}
            active={tab === "search"}
            downloadingId={downloadingId}
            error={downloadError}
            onCancel={() => showTab("library")}
            onOpen={(book, jumpTo) => {
              void openBook(book, jumpTo, homeRoute("search"));
            }}
            onOpenNote={openNote}
          />
        </View>
        {tab ? <HomeTabs tab={tab} onTab={showTab} /> : null}
      </View>
      {route.name === "words" ? (
        <WordsBrowserScreen
          books={route.books}
          onBack={() => setRoute(backFrom(route))}
          view={route.view}
          downloadingId={downloadingId}
          error={downloadError}
          onJumpToBook={(book, jumpTo, view) => {
            void openBook(book, jumpTo, { ...route, view });
          }}
        />
      ) : null}
      {route.name === "settings" ? (
        <SettingsScreen
          books={route.books}
          onBack={() => setRoute(backFrom(route))}
        />
      ) : null}
      {review ? (
        <View style={[StyleSheet.absoluteFill, route !== review && styles.hidden]}>
          <ReviewScreen
            books={review.books}
            onBack={() => setRoute(backFrom(review))}
            onOpenSource={(book, jumpTo) => {
              void openBook(book, jumpTo, review);
            }}
          />
        </View>
      ) : null}
      {route.name === "reader" ? (
        <BookReader
          key={route.book.id + (route.jumpTo?.highlightId ?? JSON.stringify(route.jumpTo?.line ?? ""))}
          book={route.book}
          jumpTo={route.jumpTo}
          loadBase64={loadOpenBookBase64}
          backLabel={backLabel(route.origin)}
          loadNotes={loadNotes}
          cameFrom={route.origin?.name === "reader" ? route.origin.book.title : undefined}
          problem={downloadError}
          onAllNotes={() => showTab("notes")}
          onOpenNote={(fingerprint, jumpTo) => {
            const target = lastBooksRef.current.find((other) => other.fingerprint === fingerprint);
            if (target) void openBook(target, jumpTo, readerRoute(route.book, undefined, route.origin));
          }}
          onOpenSettings={() => setRoute(settingsRoute(lastBooksRef.current, readerRoute(route.book, undefined, route.origin)))}
          onBack={() => setRoute(backFrom(route))}
          onOpenNotebook={() => setRoute(route.origin?.name === "notebook"
            ? route.origin : notebookRoute(route.book, route.origin))}
          onJumpGlobalMark={handleJumpGlobalMark}
        />
      ) : null}
      <Slide open={route.name === "notebook"} edge="right" style={StyleSheet.absoluteFill}>
        {route.name === "notebook" ? (
          <NotebookScreen
            book={route.book}
            view={route.view}
            onBack={() => setRoute(backFrom(route))}
            onJump={(jumpTo, view) => setRoute(readerRoute(route.book, jumpTo, { ...route, view }))}
          />
        ) : null}
      </Slide>
    </ReadingPaper>
  );
}

const styles = StyleSheet.create({
  hidden: { display: "none" },
});
