import { useEffect, useRef, useState } from "react";
import type { LibraryBook } from "../../library/catalog";
import { readBookText } from "../../reader/bookText";
import { readShelf } from "../../reader/shelfWrites";
import { searchBooks, searchMarked, searchNotes, searchText, type BookLine, type MarkedLine } from "../../search/librarySearch";
import { loadEarlierNotes, loadMarkedLines } from "../../search/loadCorpus";
import { queryTerms } from "../../search/match";
import type { TextSlice } from "../../shared/passageText";
import type { EarlierNote } from "../../shared/relatedNotes";
import { useSync } from "../sync/SyncProvider";

const DEBOUNCE_MS = 120;
const LINES = 12;

/** The text of a book, or only what was marked in it when the book was never opened on this phone. */
type Source = { book: LibraryBook; slices: TextSlice[] } | { book: LibraryBook; marked: MarkedLine[] };

export interface Found {
  query: string;
  notes: EarlierNote[];
  lines: BookLine[];
  books: LibraryBook[];
}

/** Lets a key press or a scroll in between two books. */
const pause = () => new Promise<void>((resolve) => setTimeout(resolve, 0));

/** The text of the library is held only while the search is on screen. */
export function useLibrarySearch(active: boolean, books: readonly LibraryBook[], input: string) {
  const sync = useSync();
  const [notes, setNotes] = useState<EarlierNote[] | null>(null);
  const [sources, setSources] = useState<Source[] | null>(null);
  const [found, setFound] = useState<Found | null>(null);
  const texts = useRef(new Map<string, TextSlice[]>());

  useEffect(() => {
    if (!active) return;
    const read = texts.current;
    return () => {
      read.clear();
      setSources(null);
    };
  }, [active]);

  useEffect(() => {
    if (!active) return;
    let live = true;
    const shelf = { readShelf, ...(sync ? { mergeShelf: sync.mergeShelf, recordsFor: sync.recordsFor } : {}) };
    void (async () => {
      const written = await loadEarlierNotes(books, shelf);
      if (!live) return;
      setNotes(written);
      const read: Source[] = [];
      for (const book of books) {
        const slices = texts.current.get(book.sha256) ?? await readBookText(book.sha256);
        if (slices) texts.current.set(book.sha256, slices);
        read.push(slices ? { book, slices } : { book, marked: await loadMarkedLines(book, shelf) });
        await pause();
        if (!live) return;
      }
      setSources(read);
    })().catch(() => {});
    return () => { live = false; };
  }, [active, books, sync]);

  const query = input.trim();
  useEffect(() => {
    if (!active || !notes || !sources) return;
    let live = true;
    const timer = setTimeout(() => void (async () => {
      const lines: BookLine[] = [];
      for (const source of queryTerms(query).length ? sources : []) {
        lines.push(...("slices" in source ? searchText(query, source.book, source.slices) : searchMarked(query, source.marked)));
        await pause();
        if (!live) return;
      }
      const ranked = [...lines.filter((line) => line.exact), ...lines.filter((line) => !line.exact)].slice(0, LINES);
      setFound({ query, notes: searchNotes(query, notes), lines: ranked, books: searchBooks(query, books) });
    })(), DEBOUNCE_MS);
    return () => {
      live = false;
      clearTimeout(timer);
    };
  }, [active, books, notes, query, sources]);

  return {
    found: found && queryTerms(query).length ? found : null,
    /** Books that can be searched only by their title and what was marked in them. */
    unread: sources?.filter((source) => "marked" in source).length ?? 0,
  };
}
