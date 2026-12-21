import { WordBubble, useExpandedWords } from "./WordBubble";
import { Icon } from "./Icon";
import { useListPosition } from "./useListPosition";
import { useEffect, useMemo, useState } from "react";
import { Pressable, ScrollView, Share, StyleSheet, Text, TextInput, View } from "react-native";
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
import { serif } from "./typography";
import { tokens } from "./tokens";

interface BookWordEntry {
  book: LibraryBook;
  word: WordRecord;
}

const FILTERS: { id: WordFilterOption; label: string }[] = [
  { id: "all", label: "All" },
  { id: "learning", label: "Learning" },
  { id: "learned", label: "Learned" },
];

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
    const rows = visibleEntries.map((e) => ({ bookTitle: e.book.title, word: e.word }));
    const text = format === "csv" ? exportWordsCsv(rows) : exportWordsMarkdown(rows);
    void Share.share({ message: text, title: format === "csv" ? "Vocabulary.csv" : "Vocabulary.md" });
  }

  return (
    <View testID="words-browser-screen" style={[styles.screen, { backgroundColor: palette.canvas }]}>
      <View style={[styles.header, { backgroundColor: palette.paper, borderBottomColor: palette.line }]}>
        <Pressable
          testID="words-back"
          accessibilityRole="button"
          accessibilityLabel="Back to Library"
          onPress={onBack}
          style={styles.back}
        >
          <Icon name="back" size={26} />
        </Pressable>
        <Text style={[styles.title, { color: palette.ink }]} numberOfLines={1}>
          Words ({visibleEntries.length})
        </Text>
        {visibleEntries.length > 0 ? (
          <View style={styles.exportRow}>
            <Pressable
              testID="words-export-md"
              accessibilityRole="button"
              accessibilityLabel="Export words as Markdown"
              onPress={() => handleExport("markdown")}
              style={styles.exportBtn}
            >
              <Text style={[styles.exportLabel, { color: palette.accent }]}>MD</Text>
            </Pressable>
            <Pressable
              testID="words-export-csv"
              accessibilityRole="button"
              accessibilityLabel="Export words as CSV"
              onPress={() => handleExport("csv")}
              style={styles.exportBtn}
            >
              <Text style={[styles.exportLabel, { color: palette.accent }]}>CSV</Text>
            </Pressable>
          </View>
        ) : null}
      </View>

      <ScrollView
        {...position.scrollProps}
        testID="words-list"
        automaticallyAdjustKeyboardInsets
        keyboardShouldPersistTaps="handled"
        keyboardDismissMode="on-drag"
        contentContainerStyle={{ paddingBottom: Math.max(insets.bottom, 20) }}
      >
        <View style={[styles.controls, { backgroundColor: palette.paper, borderBottomColor: palette.line }]}>
          <TextInput
            testID="words-search-input"
            accessibilityLabel="Search words or definitions"
            placeholder="Search words, definitions, or sentences…"
            placeholderTextColor={palette.muted}
            value={query}
            onChangeText={setQuery}
            autoCapitalize="none"
            autoCorrect={false}
            style={[styles.searchInput, { backgroundColor: palette.subtle, color: palette.ink }]}
          />
          <View style={styles.filterRow}>
            <View style={styles.chipGroup}>
              {FILTERS.map((opt) => {
                const active = filter === opt.id;
                return (
                  <Pressable
                    key={opt.id}
                    testID={`words-filter-${opt.id}`}
                    accessibilityRole="button"
                    accessibilityState={{ selected: active }}
                    onPress={() => setFilter(opt.id)}
                    style={[
                      styles.chip,
                      {
                        backgroundColor: active ? palette.accent : palette.paper,
                        borderColor: active ? palette.accent : palette.line,
                      },
                    ]}
                  >
                    <Text style={[styles.chipLabel, { color: active ? palette.accentInk : palette.ink }]}>{opt.label}</Text>
                  </Pressable>
                );
              })}
            </View>
            <View style={styles.chipGroup}>
              {SORTS.map((opt) => {
                const active = sort === opt.id;
                return (
                  <Pressable
                    key={opt.id}
                    testID={`words-sort-${opt.id}`}
                    accessibilityRole="button"
                    accessibilityState={{ selected: active }}
                    onPress={() => setSort(opt.id)}
                    style={[styles.sortChip, active && { borderBottomColor: palette.accent }]}
                  >
                    <Text style={[styles.sortLabel, { color: active ? palette.ink : palette.inkSecondary }]}>
                      {opt.label}
                    </Text>
                  </Pressable>
                );
              })}
            </View>
          </View>
          {booksWithWords.length > 1 || selectedBookId !== "all" ? (
            <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.bookChips}>
              <Pressable
                accessibilityRole="button"
                accessibilityState={{ selected: selectedBookId === "all" }}
                onPress={() => setSelectedBookId("all")}
                style={[
                  styles.chip,
                  {
                    backgroundColor: selectedBookId === "all" ? palette.accent : palette.paper,
                    borderColor: selectedBookId === "all" ? palette.accent : palette.line,
                  },
                ]}
              >
                <Text style={[styles.chipLabel, { color: selectedBookId === "all" ? palette.accentInk : palette.ink }]}>
                  All books
                </Text>
              </Pressable>
              {booksWithWords.map((b) => {
                const active = selectedBookId === b.fingerprint;
                return (
                  <Pressable
                    key={b.fingerprint}
                    accessibilityRole="button"
                    accessibilityState={{ selected: active }}
                    onPress={() => setSelectedBookId(b.fingerprint)}
                    style={[
                      styles.chip,
                      {
                        backgroundColor: active ? palette.accent : palette.paper,
                        borderColor: active ? palette.accent : palette.line,
                      },
                    ]}
                  >
                    <Text
                      style={[styles.chipLabel, { color: active ? palette.accentInk : palette.ink }]}
                      numberOfLines={1}
                    >
                      {b.title}
                    </Text>
                  </Pressable>
                );
              })}
            </ScrollView>
          ) : null}
        </View>

        {error ? <Text accessibilityLiveRegion="polite" style={[styles.empty, { color: palette.statusError }]}>{error}</Text> : null}
        {downloadingId ? <Text accessibilityLiveRegion="polite" style={[styles.empty, { color: palette.ink }]}>Downloading book…</Text> : null}
        {!loaded ? (
          <Text style={[styles.empty, { color: palette.inkSecondary }]}>Loading vocabulary…</Text>
        ) : visibleEntries.length === 0 ? (
          <View testID="words-empty" style={styles.emptyBox}>
            <Text style={[styles.emptyTitle, { color: palette.ink }]}>
              {entries.length === 0 ? "No saved words yet" : "No words match this filter"}
            </Text>
            <Text style={[styles.emptyBody, { color: palette.inkSecondary }]}>
              {entries.length === 0
                ? "Select any word while reading and tap Look Up to build your vocabulary automatically."
                : "Try clearing the search query or switching back to All words."}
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
                onJump={(locator) => onJumpToBook(entry.book, { locator }, { query, filter, sort, selectedBookId, expanded, scrollY: position.current() })}
              />
            );
          })
        )}
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  header: {
    flexDirection: "row",
    alignItems: "center",
    gap: 8,
    paddingHorizontal: 14,
    paddingVertical: 8,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  back: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, justifyContent: "center" },
  title: { flex: 1, fontFamily: serif, fontSize: 24, letterSpacing: -0.5 },
  exportRow: { flexDirection: "row", gap: 4 },
  exportBtn: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, alignItems: "center", justifyContent: "center" },
  exportLabel: { fontSize: 13, fontWeight: "700" },
  controls: { paddingHorizontal: 14, paddingVertical: 10, gap: 10, borderBottomWidth: StyleSheet.hairlineWidth },
  searchInput: { minHeight: tokens.touchTarget, borderRadius: 10, paddingHorizontal: 12, fontSize: 16 },
  filterRow: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", flexWrap: "wrap", gap: 8 },
  chipGroup: { flexDirection: "row", flexWrap: "wrap", gap: 6 },
  bookChips: { flexDirection: "row", gap: 6 },
  chip: {
    minHeight: 44,
    paddingHorizontal: 12,
    borderRadius: tokens.radius.chip,
    borderWidth: 1,
    justifyContent: "center",
    maxWidth: 180,
  },
  chipLabel: { fontSize: 13, fontWeight: "500" },
  sortChip: { minHeight: 44, minWidth: 44, paddingHorizontal: 7, borderBottomWidth: 2, borderColor: "transparent", alignItems: "center", justifyContent: "center" },
  sortLabel: { fontSize: 13, fontWeight: "600" },
  empty: { padding: 20, fontSize: 14 },
  emptyBox: { padding: 24, gap: 8 },
  emptyTitle: { fontSize: 17, fontWeight: "600" },
  emptyBody: { fontSize: 14, lineHeight: 21 },
});
