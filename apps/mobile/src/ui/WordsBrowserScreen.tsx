import { Icon } from "./Icon";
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
import type { JumpTo } from "./navigation";
import { useSync } from "./sync/SyncProvider";
import { useTheme } from "./ThemeProvider";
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
}: {
  books: readonly LibraryBook[];
  onBack: () => void;
  onJumpToBook: (book: LibraryBook, jumpTo?: JumpTo) => void;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const [entries, setEntries] = useState<BookWordEntry[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [query, setQuery] = useState("");
  const [filter, setFilter] = useState<WordFilterOption>("all");
  const [sort, setSort] = useState<WordSortOption>("recent");
  const [selectedBookId, setSelectedBookId] = useState<string>("all");
  const [expandedIds, setExpandedIds] = useState<Set<string>>(() => new Set());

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
    const byKey = new Map<string, BookWordEntry>();
    for (const item of scoped) byKey.set(`${item.book.fingerprint}:${item.word.id}`, item);
    const orderedWords = filterAndSortWords(
      scoped.map((e) => e.word),
      { query, filter, sort },
    );
    const result: BookWordEntry[] = [];
    const used = new Set<string>();
    for (const w of orderedWords) {
      const match = scoped.find((e) => e.word.id === w.id && !used.has(`${e.book.fingerprint}:${e.word.id}`));
      if (match) {
        used.add(`${match.book.fingerprint}:${match.word.id}`);
        result.push(match);
      }
    }
    return result;
  }, [entries, filter, query, selectedBookId, sort]);

  async function handleToggleLearned(entry: BookWordEntry) {
    const shelf = await readShelf(entry.book.fingerprint);
    const existingWords = shelf.words ?? [entry.word];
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

  function toggleExpand(key: string) {
    setExpandedIds((prev) => {
      const next = new Set(prev);
      if (next.has(key)) next.delete(key);
      else next.add(key);
      return next;
    });
  }

  return (
    <View testID="words-browser-screen" style={[styles.screen, { backgroundColor: palette.canvas }]}>
      <View style={[styles.header, { borderBottomColor: palette.line }]}>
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

      <View style={[styles.controls, { borderBottomColor: palette.line }]}>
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
                      backgroundColor: active ? palette.ink : palette.paper,
                      borderColor: active ? palette.ink : palette.line,
                    },
                  ]}
                >
                  <Text style={[styles.chipLabel, { color: active ? palette.paper : palette.ink }]}>{opt.label}</Text>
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
                  style={[styles.sortChip, active && { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.sortLabel, { color: active ? palette.ink : palette.inkSecondary }]}>
                    {opt.label}
                  </Text>
                </Pressable>
              );
            })}
          </View>
        </View>
        {booksWithWords.length > 1 ? (
          <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.bookChips}>
            <Pressable
              onPress={() => setSelectedBookId("all")}
              style={[
                styles.chip,
                {
                  backgroundColor: selectedBookId === "all" ? palette.ink : palette.paper,
                  borderColor: selectedBookId === "all" ? palette.ink : palette.line,
                },
              ]}
            >
              <Text style={[styles.chipLabel, { color: selectedBookId === "all" ? palette.paper : palette.ink }]}>
                All books
              </Text>
            </Pressable>
            {booksWithWords.map((b) => {
              const active = selectedBookId === b.fingerprint;
              return (
                <Pressable
                  key={b.fingerprint}
                  onPress={() => setSelectedBookId(b.fingerprint)}
                  style={[
                    styles.chip,
                    {
                      backgroundColor: active ? palette.ink : palette.paper,
                      borderColor: active ? palette.ink : palette.line,
                    },
                  ]}
                >
                  <Text
                    style={[styles.chipLabel, { color: active ? palette.paper : palette.ink }]}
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

      <ScrollView contentContainerStyle={{ paddingBottom: Math.max(insets.bottom, 20) }}>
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
            const expanded = expandedIds.has(key);
            const firstLookup = entry.word.lookups[0];
            return (
              <View key={key} testID={`words-row-${entry.word.id}`} style={[styles.row, { borderBottomColor: palette.line }]}>
                <Pressable
                  accessibilityRole="button"
                  onPress={() => toggleExpand(key)}
                  style={styles.rowHeader}
                >
                  <View style={styles.wordHead}>
                    <Text style={[styles.headword, { color: palette.ink }]}>{entry.word.word}</Text>
                    {entry.word.partOfSpeech ? (
                      <Text style={[styles.pos, { color: palette.inkSecondary }]}>{entry.word.partOfSpeech}</Text>
                    ) : null}
                    {entry.word.learned ? (
                      <Text style={[styles.learnedBadge, { color: palette.statusReady }]}>Learned ✓</Text>
                    ) : null}
                  </View>
                  {entry.word.definition ? (
                    <Text style={[styles.def, { color: palette.inkSecondary }]} numberOfLines={expanded ? undefined : 2}>
                      {entry.word.definition}
                    </Text>
                  ) : null}
                  <Text style={[styles.meta, { color: palette.muted }]} numberOfLines={1}>
                    {entry.book.title}
                    {firstLookup?.page ? ` · p. ${firstLookup.page}` : firstLookup?.section ? ` · ${firstLookup.section}` : ""}
                    {entry.word.lookups.length > 1 ? ` · ${entry.word.lookups.length}×` : ""}
                  </Text>
                </Pressable>

                {expanded ? (
                  <View style={styles.expanded}>
                    {entry.word.explanation ? (
                      <View style={styles.ruleRow}>
                        <View style={[styles.rule, { backgroundColor: palette.ruleAccent }]} />
                        <Text style={[styles.expandedText, { color: palette.ink }]}>{entry.word.explanation}</Text>
                      </View>
                    ) : null}
                    {firstLookup?.sentence ? (
                      <View style={styles.ruleRow}>
                        <View style={[styles.rule, { backgroundColor: palette.ruleUser }]} />
                        <Text style={[styles.quoteText, { color: palette.inkSecondary }]}>“{firstLookup.sentence}”</Text>
                      </View>
                    ) : null}
                    <View style={styles.rowActions}>
                      <Pressable
                        testID={`words-toggle-learned-${entry.word.id}`}
                        accessibilityRole="button"
                        onPress={() => void handleToggleLearned(entry)}
                        style={styles.actionBtn}
                      >
                        <Text style={[styles.actionLabel, { color: palette.accent }]}>
                          {entry.word.learned ? "Mark learning" : "Mark learned"}
                        </Text>
                      </Pressable>
                      {firstLookup?.page || firstLookup?.cfi ? (
                        <Pressable
                          accessibilityRole="button"
                          onPress={() => {
                            const locator =
                              entry.book.format === "pdf" && firstLookup.page
                                ? ({ format: "pdf", page: firstLookup.page } as const)
                                : entry.book.format === "epub" && firstLookup.cfi
                                  ? ({ format: "epub", cfi: firstLookup.cfi } as const)
                                  : undefined;
                            onJumpToBook(entry.book, locator ? { locator } : undefined);
                          }}
                          style={styles.actionBtn}
                        >
                          <Text style={[styles.actionLabel, { color: palette.ink }]}>Open in book</Text>
                        </Pressable>
                      ) : null}
                      <Pressable
                        testID={`words-delete-${entry.word.id}`}
                        accessibilityRole="button"
                        onPress={() => void handleDeleteWord(entry)}
                        style={styles.actionBtn}
                      >
                        <Text style={[styles.actionLabel, { color: palette.statusError }]}>Remove</Text>
                      </Pressable>
                    </View>
                  </View>
                ) : null}
              </View>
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
  title: { flex: 1, fontSize: 21, fontWeight: "700", letterSpacing: -0.4 },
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
  sortChip: { minHeight: 44, paddingHorizontal: 10, borderRadius: 8, justifyContent: "center" },
  sortLabel: { fontSize: 13, fontWeight: "600" },
  empty: { padding: 20, fontSize: 14 },
  emptyBox: { padding: 24, gap: 8 },
  emptyTitle: { fontSize: 17, fontWeight: "600" },
  emptyBody: { fontSize: 14, lineHeight: 21 },
  row: { paddingHorizontal: 20, paddingVertical: 16, borderBottomWidth: StyleSheet.hairlineWidth },
  rowHeader: { gap: 4 },
  wordHead: { flexDirection: "row", alignItems: "baseline", gap: 8, flexWrap: "wrap" },
  headword: { fontFamily: "serif", fontSize: 20, fontWeight: "700" },
  pos: { fontFamily: "serif", fontStyle: "italic", fontSize: 13 },
  learnedBadge: { fontSize: 12, fontWeight: "600" },
  def: { fontSize: 14, lineHeight: 20 },
  meta: { fontSize: 12, marginTop: 2, fontVariant: ["tabular-nums"] },
  expanded: { marginTop: 10, gap: 10 },
  ruleRow: { flexDirection: "row", gap: 10 },
  rule: { width: 2, borderRadius: 1 },
  expandedText: { flex: 1, fontSize: 14, lineHeight: 21 },
  quoteText: { flex: 1, fontFamily: "serif", fontStyle: "italic", fontSize: 14, lineHeight: 20 },
  rowActions: { flexDirection: "row", gap: 16, paddingTop: 2 },
  actionBtn: { minHeight: 38, justifyContent: "center" },
  actionLabel: { fontSize: 13, fontWeight: "600" },
});
