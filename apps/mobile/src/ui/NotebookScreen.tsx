import { Icon } from "./Icon";
import { useEffect, useMemo, useState } from "react";
import { Pressable, ScrollView, Share, StyleSheet, Text, TextInput, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { HighlightRecord, NoteRecord, WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { buildNotebookItems, filterNotebook, notebookCounts, type NotebookItem, type NotebookTab } from "../notebook/items";
import { queueShelfWrite, readShelf } from "../reader/shelfWrites";
import { exportAnnotationsMarkdown } from "../shared/exportMarkdown";
import { serializeShelf } from "../shared/shelf";
import { exportWordsMarkdown, removeWord, toggleWordLearned, type WordFilterOption } from "../shared/words";
import { resolveBookAnnotations } from "../sync/bookAnnotations";
import { ConflictCard } from "./sync/ConflictCard";
import { useSync } from "./sync/SyncProvider";
import { useTheme } from "./ThemeProvider";
import { tokens } from "./tokens";
import type { JumpTo } from "./navigation";

const TABS: { id: NotebookTab; label: string }[] = [
  { id: "highlights", label: "Highlights" },
  { id: "notes", label: "Notes" },
  { id: "words", label: "Words" },
];

type SortOrder = "page" | "recent";

export function NotebookScreen({
  book,
  onBack,
  onJump,
}: {
  book: LibraryBook;
  onBack: () => void;
  onJump: (jumpTo: JumpTo) => void;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const [items, setItems] = useState<NotebookItem[]>([]);
  const [highlights, setHighlights] = useState<HighlightRecord[]>([]);
  const [notes, setNotes] = useState<NoteRecord[]>([]);
  const [words, setWords] = useState<WordRecord[]>([]);
  const [tab, setTab] = useState<NotebookTab>("highlights");
  const [query, setQuery] = useState("");
  const [colorFilter, setColorFilter] = useState<number | null>(null);
  const [sortOrder, setSortOrder] = useState<SortOrder>("page");
  const [wordFilter, setWordFilter] = useState<WordFilterOption>("all");

  useEffect(() => {
    let cancelled = false;
    void (async () => {
      const loaded = await readShelf(book.fingerprint);
      const records = sync?.recordsFor(book.fingerprint) ?? [];
      const resolved = resolveBookAnnotations(
        loaded,
        records,
        sync ? (s) => sync.mergeShelf(s, book.fingerprint) : undefined,
      );
      const conflicts = (sync?.conflicts ?? []).filter((conflict) => conflict.bookId === book.fingerprint || conflict.bookId === book.id);
      const built = buildNotebookItems({
        bookId: book.fingerprint,
        bookTitle: book.title,
        highlights: resolved.highlights,
        notes: resolved.notes,
        words: resolved.words,
        conflicts,
      });
      if (!cancelled) {
        setHighlights(resolved.highlights);
        setNotes(resolved.notes);
        setWords(resolved.words);
        setItems(built);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [book.fingerprint, book.id, book.title, sync, sync?.isPaired, sync?.status.lastSyncedAt]);

  const counts = useMemo(() => notebookCounts(items), [items]);
  const wordsById = useMemo(() => new Map(words.map((w) => [w.id, w])), [words]);

  const visible = useMemo(() => {
    const base = filterNotebook(items, tab);
    const needle = query.trim().toLowerCase();
    const filtered = base.filter((item) => {
      if (tab === "highlights" && colorFilter !== null && item.color !== colorFilter) return false;
      if (tab === "words" && wordFilter !== "all") {
        const w = wordsById.get(item.id);
        if (wordFilter === "learned" && !w?.learned) return false;
        if (wordFilter === "learning" && w?.learned) return false;
      }
      if (!needle) return true;
      return (
        item.quote.toLowerCase().includes(needle) ||
        (item.note?.toLowerCase().includes(needle) ?? false) ||
        item.locationLabel.toLowerCase().includes(needle)
      );
    });
    if (sortOrder === "recent") return [...filtered].reverse();
    return [...filtered].sort((a, b) => (a.page ?? Number.MAX_SAFE_INTEGER) - (b.page ?? Number.MAX_SAFE_INTEGER));
  }, [colorFilter, items, query, sortOrder, tab, wordFilter, wordsById]);

  function handleExport() {
    if (tab === "words") {
      const md = exportWordsMarkdown(words.map((word) => ({ bookTitle: book.title, word })));
      void Share.share({ message: md, title: `${book.title} — Words.md` });
    } else {
      const md = exportAnnotationsMarkdown(book.title, highlights, notes);
      void Share.share({ message: md, title: `${book.title} — Notes.md` });
    }
  }

  async function handleToggleLearned(wordId: string) {
    const shelf = await readShelf(book.fingerprint);
    const nextWords = toggleWordLearned(shelf.words ?? words, wordId);
    await queueShelfWrite(book.fingerprint, serializeShelf({ ...shelf, words: nextWords }));
    const updated = nextWords.find((w) => w.id === wordId);
    if (updated) void sync?.putWord?.(book.fingerprint, updated);
    setWords(nextWords);
  }

  async function handleDeleteWord(wordId: string) {
    const shelf = await readShelf(book.fingerprint);
    const nextWords = removeWord(shelf.words ?? words, wordId);
    await queueShelfWrite(book.fingerprint, serializeShelf({ ...shelf, words: nextWords }));
    void sync?.deleteWord?.(book.fingerprint, wordId);
    setWords(nextWords);
    setItems((prev) => prev.filter((item) => !(item.tab === "words" && item.id === wordId)));
  }

  return (
    <View style={[styles.screen, { backgroundColor: palette.canvas }]} testID="notebook-screen">
      <View style={[styles.header, { borderBottomColor: palette.line }]}>
        <Pressable testID="notebook-back" onPress={onBack} style={styles.back} accessibilityLabel="Back">
          <Icon name="back" size={26} />
        </Pressable>
        <Text style={[styles.title, { color: palette.ink }]} numberOfLines={1}>
          {book.title}
        </Text>
        {items.length > 0 ? (
          <Pressable
            testID="notebook-export"
            accessibilityRole="button"
            accessibilityLabel="Export as Markdown"
            onPress={handleExport}
            style={styles.exportBtn}
          >
            <Text style={[styles.exportLabel, { color: palette.accent }]}>Export</Text>
          </Pressable>
        ) : null}
      </View>

      <View style={styles.tabs}>
        {TABS.map((entry) => {
          const on = tab === entry.id;
          return (
            <Pressable
              key={entry.id}
              testID={`notebook-tab-${entry.id}`}
              onPress={() => setTab(entry.id)}
              accessibilityRole="tab"
              accessibilityState={{ selected: on }}
              style={[styles.tab, { borderBottomColor: on ? palette.accent : "transparent" }]}
            >
              <Text style={[styles.tabLabel, { color: on ? palette.accent : palette.inkSecondary }, on ? styles.tabLabelOn : null]}>
                {entry.label} {counts[entry.id]}
              </Text>
            </Pressable>
          );
        })}
      </View>

      <View style={[styles.filterBar, { borderBottomColor: palette.line }]}>
        <TextInput
          testID="notebook-search"
          accessibilityLabel="Filter notebook entries"
          placeholder={`Filter ${tab}…`}
          placeholderTextColor={palette.muted}
          value={query}
          onChangeText={setQuery}
          autoCapitalize="none"
          autoCorrect={false}
          style={[styles.searchInput, { backgroundColor: palette.subtle, color: palette.ink }]}
        />

        {tab === "highlights" ? (
          <View style={styles.filterControls}>
            <View style={styles.colorDots}>
              <Pressable
                testID="notebook-color-all"
                accessibilityRole="button"
                accessibilityLabel="All highlight colors"
                onPress={() => setColorFilter(null)}
                style={[
                  styles.allDot,
                  {
                    backgroundColor: colorFilter === null ? palette.ink : palette.paper,
                    borderColor: palette.line,
                  },
                ]}
              >
                <Text style={[styles.allDotText, { color: colorFilter === null ? palette.paper : palette.ink }]}>All</Text>
              </Pressable>
              {tokens.highlight.palette.map((swatch) => {
                const on = colorFilter === swatch.id;
                return (
                  <Pressable
                    key={swatch.id}
                    testID={`notebook-color-${swatch.id}`}
                    accessibilityRole="button"
                    accessibilityLabel={`Filter by ${swatch.name}`}
                    onPress={() => setColorFilter(on ? null : swatch.id)}
                    style={[
                      styles.dot,
                      {
                        backgroundColor: swatch.hex,
                        borderColor: on ? palette.ink : "transparent",
                      },
                    ]}
                  />
                );
              })}
            </View>
            <Pressable
              testID="notebook-sort-toggle"
              accessibilityRole="button"
              onPress={() => setSortOrder((prev) => (prev === "page" ? "recent" : "page"))}
              style={styles.sortBtn}
            >
              <Text style={[styles.sortLabel, { color: palette.accent }]}>
                {sortOrder === "page" ? "By page" : "Recent"}
              </Text>
            </Pressable>
          </View>
        ) : null}

        {tab === "words" ? (
          <View style={styles.wordFilterRow}>
            {(["all", "learning", "learned"] as const).map((opt) => {
              const on = wordFilter === opt;
              return (
                <Pressable
                  key={opt}
                  testID={`notebook-word-filter-${opt}`}
                  accessibilityRole="button"
                  onPress={() => setWordFilter(opt)}
                  style={[
                    styles.wordChip,
                    {
                      backgroundColor: on ? palette.ink : palette.paper,
                      borderColor: on ? palette.ink : palette.line,
                    },
                  ]}
                >
                  <Text style={[styles.wordChipLabel, { color: on ? palette.paper : palette.ink }]}>
                    {opt === "all" ? "All" : opt === "learning" ? "Learning" : "Learned"}
                  </Text>
                </Pressable>
              );
            })}
          </View>
        ) : null}
      </View>

      <ScrollView contentContainerStyle={{ paddingBottom: Math.max(insets.bottom, 16) }}>
        {visible.length === 0 ? (
          <Text style={[styles.empty, { color: palette.inkSecondary }]}>
            {query.trim() || colorFilter !== null
              ? "No entries match your filter."
              : tab === "words"
                ? "Select any word while reading and tap Look Up to save it here."
                : "Long-press text to highlight it."}
          </Text>
        ) : (
          visible.map((item) => {
            const wordObj = item.tab === "words" ? wordsById.get(item.id) : undefined;
            return (
              <View key={`${item.tab}-${item.id}`} style={[styles.row, { borderBottomColor: palette.line }]}>
                <Pressable
                  testID={`notebook-item-${item.id}`}
                  onPress={() => {
                    const firstLookup = wordObj?.lookups[0];
                    const page = item.page ?? firstLookup?.page;
                    const cfi = item.cfi ?? firstLookup?.cfi;
                    const locator =
                      book.format === "pdf" && typeof page === "number" && page > 0
                        ? ({ format: "pdf", page } as const)
                        : book.format === "epub" && cfi
                          ? ({ format: "epub", cfi } as const)
                          : undefined;
                    if (item.tab !== "words") {
                      onJump(locator ? { highlightId: item.id, locator } : { highlightId: item.id });
                    } else if (locator) {
                      onJump({ locator });
                    }
                  }}
                  style={styles.rowPress}
                >
                  <View
                    style={[
                      styles.bar,
                      {
                        backgroundColor:
                          item.tab === "words"
                            ? wordObj?.learned
                              ? palette.statusReady
                              : palette.ruleAccent
                            : tokens.highlight.palette.find((swatch) => swatch.id === item.color)?.hex ?? palette.line,
                      },
                    ]}
                  />
                  <View style={styles.body}>
                    {item.conflict ? <ConflictCard conflict={item.conflict} /> : null}
                    <View style={styles.quoteHead}>
                      <Text style={[styles.quote, { color: palette.ink }]} numberOfLines={2}>
                        {item.quote}
                      </Text>
                      {wordObj?.learned ? (
                        <Text style={[styles.learnedTag, { color: palette.statusReady }]}>Learned ✓</Text>
                      ) : null}
                    </View>
                    {item.note ? <Text style={[styles.note, { color: palette.inkSecondary }]}>{item.note}</Text> : null}
                    {wordObj?.explanation ? (
                      <Text style={[styles.explanation, { color: palette.ink }]}>{wordObj.explanation}</Text>
                    ) : null}
                    {item.locationLabel ? (
                      <Text style={[styles.caption, { color: palette.muted }]}>{item.locationLabel}</Text>
                    ) : null}
                  </View>
                </Pressable>

                {item.tab === "words" && wordObj ? (
                  <View style={styles.wordRowActions}>
                    <Pressable
                      testID={`notebook-word-learned-${item.id}`}
                      accessibilityRole="button"
                      onPress={() => void handleToggleLearned(item.id)}
                      style={styles.inlineBtn}
                    >
                      <Text style={[styles.inlineBtnLabel, { color: palette.accent }]}>
                        {wordObj.learned ? "Mark learning" : "Mark learned"}
                      </Text>
                    </Pressable>
                    <Pressable
                      testID={`notebook-word-delete-${item.id}`}
                      accessibilityRole="button"
                      onPress={() => void handleDeleteWord(item.id)}
                      style={styles.inlineBtn}
                    >
                      <Text style={[styles.inlineBtnLabel, { color: palette.statusError }]}>Remove</Text>
                    </Pressable>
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
  title: { flex: 1, fontSize: 17, fontWeight: "600" },
  exportBtn: { minHeight: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 8 },
  exportLabel: { fontSize: 14, fontWeight: "600" },
  tabs: { flexDirection: "row", gap: 6, paddingHorizontal: 14, paddingTop: 10, paddingBottom: 6 },
  tab: { flex: 1, minHeight: 44, borderBottomWidth: 3, alignItems: "center", justifyContent: "center" },
  tabLabel: { fontSize: 13 },
  tabLabelOn: { fontWeight: "600" },
  filterBar: { paddingHorizontal: 14, paddingBottom: 10, gap: 8, borderBottomWidth: StyleSheet.hairlineWidth },
  searchInput: { minHeight: 44, borderRadius: 10, paddingHorizontal: 12, fontSize: 16 },
  filterControls: { flexDirection: "row", flexWrap: "wrap", alignItems: "center", justifyContent: "space-between", gap: 8 },
  colorDots: { flexDirection: "row", alignItems: "center", gap: 6 },
  allDot: {
    minHeight: 28,
    paddingHorizontal: 10,
    borderRadius: 999,
    borderWidth: 1,
    justifyContent: "center",
    alignItems: "center",
  },
  allDotText: { fontSize: 12, fontWeight: "600" },
  dot: { width: 24, height: 24, borderRadius: 12, borderWidth: 2 },
  sortBtn: { minHeight: 44, justifyContent: "center", paddingHorizontal: 4 },
  sortLabel: { fontSize: 13, fontWeight: "600" },
  wordFilterRow: { flexDirection: "row", flexWrap: "wrap", gap: 6 },
  wordChip: { minHeight: 44, paddingHorizontal: 12, borderRadius: 999, borderWidth: 1, justifyContent: "center" },
  wordChipLabel: { fontSize: 12, fontWeight: "600" },
  empty: {
    fontSize: tokens.type.caption.size,
    lineHeight: tokens.type.caption.lineHeight,
    paddingHorizontal: 14,
    paddingTop: tokens.space[4],
  },
  row: {
    paddingHorizontal: 14,
    paddingVertical: 10,
    borderBottomWidth: StyleSheet.hairlineWidth,
    gap: 6,
  },
  rowPress: { flexDirection: "row", gap: 10 },
  bar: { width: 3, borderRadius: tokens.radius.highlightBar },
  body: { flex: 1, gap: 4 },
  quoteHead: { flexDirection: "row", alignItems: "baseline", justifyContent: "space-between", gap: 8 },
  quote: {
    flex: 1,
    fontFamily: "serif",
    fontSize: 17,
    lineHeight: 25,
  },
  learnedTag: { fontSize: 12, fontWeight: "600" },
  note: { fontSize: 13, marginTop: 2 },
  explanation: { fontSize: 13, lineHeight: 19 },
  caption: { fontSize: 12, marginTop: 2, fontVariant: ["tabular-nums"] },
  wordRowActions: { flexDirection: "row", gap: 16, paddingLeft: 13 },
  inlineBtn: { minHeight: 44, justifyContent: "center" },
  inlineBtnLabel: { fontSize: 13, fontWeight: "600" },
});
