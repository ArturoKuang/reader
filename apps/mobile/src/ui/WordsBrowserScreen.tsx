import { WordBubble, WordFilters, useExpandedWords } from "./WordBubble";
import { Icon } from "./Icon";
import { useListPosition } from "./useListPosition";
import { useEffect, useMemo, useState } from "react";
import { Pressable, ScrollView, Share, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { queueShelfWrite, readShelf } from "../reader/shelfWrites";
import { serializeShelf } from "../shared/shelf";
import {
  exportWordsCsv,
  exportWordsMarkdown,
  filterAndSortWords,
  removeWord,
  toggleWordLearned,
  type WordFilterOption,
  type WordSortOption,
} from "../shared/words";
import { resolveBookAnnotations } from "../sync/bookAnnotations";
import type { JumpTo, WordsView } from "./navigation";
import { useSync } from "./sync/SyncProvider";
import { useTheme } from "./ThemeProvider";
import { layout, PaperAction, PaperField, PaperHeader, SectionLabel, typeRamp } from "./Paper";
import { Unfold } from "./CardMotion";

interface BookWordEntry {
  book: LibraryBook;
  word: WordRecord;
}

const SORTS: { id: WordSortOption; label: string }[] = [
  { id: "recent", label: "Recent" },
  { id: "alpha", label: "A–Z" },
  { id: "page", label: "Page" },
];

export function WordsBrowserScreen({
  books,
  onBack,
  onJumpToBook,
  view,
  error,
  downloadingId,
}: {
  books: readonly LibraryBook[];
  onBack: () => void;
  onJumpToBook: (book: LibraryBook, jumpTo: JumpTo, view: WordsView) => void;
  view?: WordsView;
  error?: string | null;
  downloadingId?: string | null;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const [entries, setEntries] = useState<BookWordEntry[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [panel, setPanel] = useState<"share" | "filter" | null>(null);
  const [query, setQuery] = useState(view?.query ?? "");
  const [filter, setFilter] = useState<WordFilterOption>(view?.filter ?? "all");
  const [sort, setSort] = useState<WordSortOption>(view?.sort ?? "recent");
  const [selectedBookId, setSelectedBookId] = useState<string>(view?.selectedBookId ?? "all");
  const { expanded, toggle } = useExpandedWords(view?.expanded);

  const position = useListPosition(loaded, view?.scrollY);

  useEffect(() => {
    let cancelled = false;
    void (async () => {
      const collected: BookWordEntry[] = [];
      for (const book of books) {
        const shelf = await readShelf(book.fingerprint);
        const records = sync?.recordsFor(book.fingerprint) ?? [];
        const resolved = resolveBookAnnotations(
          shelf,
          records,
          sync ? (s) => sync.mergeShelf(s, book.fingerprint) : undefined,
        );
        for (const word of resolved.words) {
          collected.push({ book, word });
        }
      }
      if (!cancelled) {
        setEntries(collected);
        setLoaded(true);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [books, sync]);

  const booksWithWords = useMemo(() => {
    const map = new Map<string, LibraryBook>();
    for (const item of entries) map.set(item.book.fingerprint, item.book);
    return [...map.values()];
  }, [entries]);

  const visibleEntries = useMemo(() => {
    const scoped = selectedBookId === "all" ? entries : entries.filter((e) => e.book.fingerprint === selectedBookId);
    // A normalized word id can belong to several books. Match the exact record
    // returned by the filter so the source, explanation and mutations stay paired.
    const byRecord = new Map(scoped.map((entry) => [entry.word, entry]));
    return filterAndSortWords(Array.from(byRecord.keys()), { query, filter, sort })
      .map((word) => byRecord.get(word)!);
  }, [entries, filter, query, selectedBookId, sort]);

  async function handleToggleLearned(entry: BookWordEntry) {
    const shelf = await readShelf(entry.book.fingerprint);
    const saved = shelf.words ?? [];
    const existingWords = saved.some((item) => item.id === entry.word.id) ? saved : [entry.word, ...saved];
    const nextWords = toggleWordLearned(existingWords, entry.word.id);
    await queueShelfWrite(entry.book.fingerprint, serializeShelf({ ...shelf, words: nextWords }));
    const updated = nextWords.find((w) => w.id === entry.word.id);
    if (updated) void sync?.putWord?.(entry.book.fingerprint, updated);
    setEntries((prev) =>
      prev.map((item) =>
        item.book.fingerprint === entry.book.fingerprint && item.word.id === entry.word.id
          ? { ...item, word: { ...item.word, learned: !item.word.learned } }
          : item,
      ),
    );
  }

  async function handleDeleteWord(entry: BookWordEntry) {
    const shelf = await readShelf(entry.book.fingerprint);
    const nextWords = removeWord(shelf.words ?? [], entry.word.id);
    await queueShelfWrite(entry.book.fingerprint, serializeShelf({ ...shelf, words: nextWords }));
    void sync?.deleteWord?.(entry.book.fingerprint, entry.word.id);
    setEntries((prev) =>
      prev.filter((item) => !(item.book.fingerprint === entry.book.fingerprint && item.word.id === entry.word.id)),
    );
  }

  function handleExport(format: "markdown" | "csv") {
    setPanel(null);
    const rows = visibleEntries.map((e) => ({ bookTitle: e.book.title, word: e.word }));
    const text = format === "csv" ? exportWordsCsv(rows) : exportWordsMarkdown(rows);
    void Share.share({ message: text, title: format === "csv" ? "Vocabulary.csv" : "Vocabulary.md" });
  }

  const selectedBook = books.find((book) => book.fingerprint === selectedBookId);
  const sortLabel = SORTS.find((item) => item.id === sort)?.label ?? "Sort";
  const noun = visibleEntries.length === 1 ? "word" : "words";

  return (
    <View testID="words-browser-screen" style={[styles.screen, { backgroundColor: palette.paper }]}>
      <View style={styles.column}>
        <PaperHeader
          title="Word Bank"
          backTestID="words-back"
          backLabel="Back to Library"
          onBack={onBack}
          trailing={visibleEntries.length > 0 && (
            <PaperAction
              testID="words-share"
              label="Export words"
              icon="share"
              iconOnly
              selected={panel === "share"}
              onPress={() => setPanel(panel === "share" ? null : "share")}
            />
          )}
        />
        <Unfold open={panel === "share" && visibleEntries.length > 0}>
          <View style={[styles.share, { borderBottomColor: palette.line }]}>
            <Text style={[typeRamp.meta, { color: palette.muted }]}>Export {visibleEntries.length} {noun}</Text>
            <PaperAction testID="words-export-md" label="Markdown" onPress={() => handleExport("markdown")} />
            <PaperAction testID="words-export-csv" label="CSV" onPress={() => handleExport("csv")} />
          </View>
        </Unfold>
        <ScrollView
          {...position.scrollProps}
          testID="words-list"
          automaticallyAdjustKeyboardInsets
          keyboardShouldPersistTaps="handled"
          keyboardDismissMode="on-drag"
          contentContainerStyle={{ paddingBottom: Math.max(insets.bottom, 20) }}
        >
          <View style={[styles.controls, { borderBottomColor: palette.line }]}>
            <PaperField
              testID="words-search-input"
              accessibilityLabel="Search words, definitions or sentences"
              placeholder={loaded ? `Search ${visibleEntries.length} ${noun}` : "Search words"}
              value={query}
              onChangeText={setQuery}
            />
            <View style={styles.filterRow}>
              <WordFilters filter={filter} onChange={setFilter} />
              <Pressable
                testID="words-filter-sort"
                accessibilityRole="button"
                accessibilityLabel={`Filter by book and sort. Current order, ${sortLabel}`}
                accessibilityState={{ expanded: panel === "filter" }}
                onPress={() => setPanel(panel === "filter" ? null : "filter")}
                style={styles.sortButton}
              >
                <Icon name="filter" size={17} color={palette.accent} />
                <Text style={[typeRamp.label, { color: palette.accent }]}>{sortLabel}</Text>
              </Pressable>
            </View>
            {selectedBookId !== "all" ? (
              <Pressable
                testID="words-clear-book"
                accessibilityRole="button"
                accessibilityLabel={`Clear book filter ${selectedBook?.title ?? ""}`}
                style={styles.clearBook}
                onPress={() => setSelectedBookId("all")}
              >
                <Text style={[typeRamp.folio, { color: palette.accent, flexShrink: 1 }]} numberOfLines={1}>
                  {selectedBook?.title || "Selected book"}
                </Text>
                <Icon name="close" color={palette.accent} size={15} />
              </Pressable>
            ) : null}
            <Unfold open={panel === "filter"}>
              <View style={[styles.drawer, { borderTopColor: palette.line }]}>
                <View style={styles.filterRow}>
                  <SectionLabel>Sort</SectionLabel>
                  {SORTS.map((option) => (
                    <PaperAction
                      key={option.id}
                      testID={`words-sort-${option.id}`}
                      label={option.label}
                      selected={sort === option.id}
                      icon={sort === option.id ? "check" : undefined}
                      onPress={() => setSort(option.id)}
                    />
                  ))}
                </View>
                {booksWithWords.length > 1 || selectedBookId !== "all" ? (
                  <>
                    <SectionLabel>Book</SectionLabel>
                    <ScrollView nestedScrollEnabled keyboardShouldPersistTaps="handled" style={styles.bookList}>
                      {[{ fingerprint: "all", title: "All books" }, ...booksWithWords].map((item) => {
                        const active = selectedBookId === item.fingerprint;
                        return (
                          <Pressable
                            key={item.fingerprint}
                            testID={`words-book-${item.fingerprint}`}
                            accessibilityRole="button"
                            accessibilityState={{ selected: active }}
                            onPress={() => { setSelectedBookId(item.fingerprint); setPanel(null); }}
                            style={styles.bookRow}
                          >
                            <Text numberOfLines={2} style={[typeRamp.passage, { color: active ? palette.accent : palette.ink, flex: 1 }]}>
                              {item.title}
                            </Text>
                            {active ? <Icon name="check" color={palette.accent} size={16} /> : null}
                          </Pressable>
                        );
                      })}
                    </ScrollView>
                  </>
                ) : null}
              </View>
            </Unfold>
          </View>

          {error ? <Text accessibilityLiveRegion="polite" style={[styles.message, { color: palette.statusError }]}>{error}</Text> : null}
          {downloadingId ? <Text accessibilityLiveRegion="polite" style={[styles.message, { color: palette.ink }]}>Downloading book…</Text> : null}
          {!loaded ? (
            <Text style={[styles.message, { color: palette.inkSecondary }]}>Loading vocabulary…</Text>
          ) : visibleEntries.length === 0 ? (
            <View testID="words-empty" style={styles.empty}>
              <Text style={[typeRamp.heading, { color: palette.ink }]}>
                {entries.length === 0 ? "No saved words yet" : "No matching words"}
              </Text>
              <Text style={[typeRamp.body, { color: palette.inkSecondary }]}>
                {entries.length === 0
                  ? "Hold a word while reading, see what it means, and tap Keep meaning."
                  : "Try a different search or change the filters."}
              </Text>
            </View>
          ) : (
            visibleEntries.map((entry) => {
              const key = `${entry.book.fingerprint}:${entry.word.id}`;
              return (
                <WordBubble
                  key={key}
                  book={entry.book}
                  word={entry.word}
                  expanded={expanded.has(key)}
                  onToggle={() => toggle(key)}
                  onLearn={() => void handleToggleLearned(entry)}
                  onRemove={() => void handleDeleteWord(entry)}
                  onJump={(locator) => onJumpToBook(entry.book, { locator }, {
                    query, filter, sort, selectedBookId, expanded, scrollY: position.current(),
                  })}
                />
              );
            })
          )}
        </ScrollView>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, alignItems: "center" },
  column: { flex: 1, width: "100%", maxWidth: layout.maxWidth },
  share: {
    flexDirection: "row", flexWrap: "wrap", gap: layout.inset, alignItems: "center", justifyContent: "flex-end",
    marginHorizontal: layout.gutter, borderBottomWidth: layout.hairline,
  },
  controls: { marginHorizontal: layout.gutter, paddingTop: 8, borderBottomWidth: layout.hairline, marginBottom: 4 },
  filterRow: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", flexWrap: "wrap", columnGap: 6 },
  sortButton: { flexDirection: "row", alignItems: "center", gap: 5, minHeight: layout.target },
  clearBook: { flexDirection: "row", gap: 6, minHeight: layout.target, alignItems: "center" },
  drawer: { borderTopWidth: layout.hairline, paddingBottom: 6 },
  bookList: { maxHeight: 208 },
  bookRow: { flexDirection: "row", alignItems: "center", gap: 6, minHeight: layout.target, paddingVertical: 5 },
  message: { ...typeRamp.body, marginHorizontal: layout.gutter, marginTop: layout.inset },
  empty: { paddingHorizontal: layout.gutter, paddingVertical: 30, gap: 6 },
});
