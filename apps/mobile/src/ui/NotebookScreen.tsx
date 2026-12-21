import { Icon } from "./Icon";
import { useListPosition } from "./useListPosition";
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
import { cardPalette, tokens } from "./tokens";
import { WordBubble, useExpandedWords } from "./WordBubble";
import { serif } from "./typography";
import type { NotebookView } from "./navigation";
import { passageLocator, type JumpTo } from "../shared/navigation";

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
  view,
}: {
  book: LibraryBook;
  onBack: () => void;
  onJump: (jumpTo: JumpTo, view: NotebookView) => void;
  view?: NotebookView;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const colors = useMemo(() => cardPalette(palette.paper), [palette.paper]);
  const { expanded, toggle } = useExpandedWords(view?.expanded);
  const [items, setItems] = useState<NotebookItem[]>([]);
  const [highlights, setHighlights] = useState<HighlightRecord[]>([]);
  const [notes, setNotes] = useState<NoteRecord[]>([]);
  const [words, setWords] = useState<WordRecord[]>([]);
  const [tab, setTab] = useState<NotebookTab>(view?.tab ?? "highlights");
  const [query, setQuery] = useState(view?.query ?? "");
  const [colorFilter, setColorFilter] = useState<number | null>(view?.colorFilter ?? null);
  const [sortOrder, setSortOrder] = useState<SortOrder>(view?.sortOrder ?? "page");
  const [wordFilter, setWordFilter] = useState<WordFilterOption>(view?.wordFilter ?? "all");

  const position = useListPosition(items.length > 0, view?.scrollY);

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
      if (tab === "words" && needle) {
        const w = wordsById.get(item.id);
        if (w?.explanation?.toLowerCase().includes(needle) ||
            w?.lookups.some((lookup) => lookup.sentence.toLowerCase().includes(needle))) return true;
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

  function jumpToSource(jump: JumpTo) {
    onJump(jump, { tab, query, colorFilter, sortOrder, wordFilter, expanded, scrollY: position.current() });
  }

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
    const target = wordsById.get(wordId);
    if (!target) return;
    const saved = shelf.words ?? [];
    const nextWords = toggleWordLearned(saved.some((w) => w.id === wordId) ? saved : [target, ...saved], wordId);
    await queueShelfWrite(book.fingerprint, serializeShelf({ ...shelf, words: nextWords }));
    const updated = nextWords.find((w) => w.id === wordId);
    if (updated) void sync?.putWord?.(book.fingerprint, updated);
    setWords((current) => toggleWordLearned(current, wordId));
  }

  async function handleDeleteWord(wordId: string) {
    const shelf = await readShelf(book.fingerprint);
    const nextWords = removeWord(shelf.words ?? words, wordId);
    await queueShelfWrite(book.fingerprint, serializeShelf({ ...shelf, words: nextWords }));
    void sync?.deleteWord?.(book.fingerprint, wordId);
    setWords((current) => removeWord(current, wordId));
    setItems((prev) => prev.filter((item) => !(item.tab === "words" && item.id === wordId)));
  }

  return (
    <View style={[styles.screen, { backgroundColor: palette.canvas }]} testID="notebook-screen">
      <View style={[styles.header, { backgroundColor: palette.paper, borderBottomColor: palette.line }]}>
        <Pressable testID="notebook-back" onPress={onBack} style={styles.back} accessibilityLabel="Back" accessibilityRole="button">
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

      <View style={[styles.tabs, { backgroundColor: palette.paper }]} accessibilityRole="tablist">
        {TABS.map((entry) => {
          const on = tab === entry.id;
          return (
            <Pressable
              key={entry.id}
              testID={`notebook-tab-${entry.id}`}
              onPress={() => { position.top(); setTab(entry.id); }}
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

      <ScrollView
        {...position.scrollProps}
        testID="notebook-list"
        automaticallyAdjustKeyboardInsets
        keyboardShouldPersistTaps="handled"
        keyboardDismissMode="on-drag"
        contentContainerStyle={{ paddingBottom: Math.max(insets.bottom, 16) }}
      >
        <View style={[styles.filterBar, { borderBottomColor: palette.line, backgroundColor: palette.paper }]}>
          <View style={styles.filterControls}>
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
              <Pressable
                testID="notebook-sort-toggle"
                accessibilityRole="button"
                accessibilityLabel={sortOrder === "page" ? "By page, sort by recent" : "Recent, sort by page"}
                onPress={() => setSortOrder((prev) => (prev === "page" ? "recent" : "page"))}
                style={styles.sortBtn}
              >
                <Text style={[styles.sortLabel, { color: palette.accent }]}>
                  {sortOrder === "page" ? "By page" : "Recent"}
                </Text>
              </Pressable>
            ) : null}
          </View>

          {tab === "highlights" ? (
            <View style={styles.colorDots}>
              <Pressable
                testID="notebook-color-all"
                accessibilityRole="button"
                accessibilityLabel="All highlight colors"
                accessibilityState={{ selected: colorFilter === null }}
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
                    accessibilityState={{ selected: on }}
                    onPress={() => setColorFilter(on ? null : swatch.id)}
                    style={styles.colorTarget}
                  >
                    <View style={[styles.dot, { backgroundColor: swatch.hex, borderColor: on ? palette.accent : palette.line }]}>
                      {on ? <Text style={styles.dotCheck}>✓</Text> : null}
                    </View>
                  </Pressable>
                );
              })}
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
                    accessibilityState={{ selected: on }}
                    onPress={() => setWordFilter(opt)}
                    style={[
                      styles.wordChip,
                      {
                        backgroundColor: on ? palette.accent : palette.paper,
                        borderColor: on ? palette.accent : palette.line,
                      },
                    ]}
                  >
                    <Text style={[styles.wordChipLabel, { color: on ? palette.accentInk : palette.ink }]}>
                      {opt === "all" ? "All" : opt === "learning" ? "Learning" : "Learned"}
                    </Text>
                  </Pressable>
                );
              })}
            </View>
          ) : null}
        </View>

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
            if (item.tab === "words") {
              const word = wordsById.get(item.id);
              if (!word) return null;
              return (
                <View key={item.id}>
                  {item.conflict ? <ConflictCard conflict={item.conflict} /> : null}
                  <WordBubble
                    book={book}
                    word={word}
                    inNotebook
                    expanded={expanded.has(item.id)}
                    onToggle={() => toggle(item.id)}
                    onLearn={() => void handleToggleLearned(item.id)}
                    onRemove={() => void handleDeleteWord(item.id)}
                    onJump={(locator) => jumpToSource({ locator })}
                  />
                </View>
              );
            }
            const swatch = tokens.highlight.palette.find((entry) => entry.id === item.color);
            const notesTab = tab === "notes";
            return (
              <View key={`${item.tab}-${item.id}`} style={styles.row}>
                {item.conflict ? <ConflictCard conflict={item.conflict} /> : null}
                <Pressable
                  testID={`notebook-item-${item.id}`}
                  accessibilityRole="button"
                  accessibilityHint="Open this passage in the book"
                  onPress={() => {
                    const locator = passageLocator(book.format, item.page, item.cfi);
                    jumpToSource(locator ? { highlightId: item.id, locator } : { highlightId: item.id });
                  }}
                  style={[styles.rowPress, {
                    backgroundColor: item.note ? colors.note : palette.paper,
                    borderColor: item.note ? colors.noteEdge : palette.line,
                  }]}
                >
                  <View style={styles.captionRow}>
                    {item.note ? <Icon name="note" size={16} color={colors.noteInk} /> : null}
                    {swatch ? <View style={[styles.swatch, { backgroundColor: swatch.hex }]} /> : null}
                    <Text style={[styles.caption, { color: colors.muted }]}>
                      {[item.locationLabel, swatch?.name].filter(Boolean).join(" · ") || "Page note"}
                    </Text>
                    <Icon name="next" color={colors.noteInk} size={16} />
                  </View>
                  {notesTab ? <Text style={[styles.note, { color: colors.noteInk }]}>{item.note}</Text> : null}
                  {item.quote ? (
                    <Text style={[styles.quote, { color: colors.ink }, notesTab && styles.excerpt]} numberOfLines={2}>
                      {item.quote}
                    </Text>
                  ) : null}
                  {!notesTab && item.note ? <Text style={[styles.note, { color: colors.noteInk }]}>{item.note}</Text> : null}
                </Pressable>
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
  title: { flex: 1, fontFamily: serif, fontSize: 19, fontStyle: "italic" },
  exportBtn: { minHeight: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 8 },
  exportLabel: { fontSize: 14, fontWeight: "600" },
  tabs: { flexDirection: "row", gap: 6, paddingHorizontal: 14, paddingTop: 10, paddingBottom: 6 },
  tab: { flex: 1, minHeight: 44, borderBottomWidth: 3, alignItems: "center", justifyContent: "center" },
  tabLabel: { fontFamily: serif, fontSize: 15, textAlign: "center" },
  tabLabelOn: { fontWeight: "600" },
  filterBar: { paddingHorizontal: 14, paddingBottom: 10, gap: 8, borderBottomWidth: StyleSheet.hairlineWidth },
  searchInput: { flex: 1, minHeight: 44, borderRadius: 10, paddingHorizontal: 12, fontSize: 16 },
  filterControls: { flexDirection: "row", flexWrap: "wrap", alignItems: "center", justifyContent: "space-between", gap: 8 },
  colorDots: { justifyContent: "space-between", flexDirection: "row", flexWrap: "wrap", alignItems: "center" },
  allDot: {
    minHeight: tokens.touchTarget, minWidth: tokens.touchTarget,
    borderRadius: 999,
    borderWidth: 1,
    justifyContent: "center",
    alignItems: "center",
  },
  allDotText: { fontSize: 12, fontWeight: "600" },
  colorTarget: { width: tokens.touchTarget, height: tokens.touchTarget, alignItems: "center", justifyContent: "center" },
  dot: { width: 26, height: 26, borderRadius: 13, borderWidth: 2, alignItems: "center", justifyContent: "center" },
  dotCheck: { color: "#111719", fontSize: 14, fontWeight: "700" },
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
  row: { paddingHorizontal: 14, paddingTop: 10, gap: 8 },
  rowPress: { minHeight: tokens.touchTarget, borderWidth: 1, borderRadius: tokens.radius.card, padding: 14, gap: 7 },
  captionRow: { flexDirection: "row", alignItems: "center", gap: 6 },
  swatch: { width: 10, height: 10, borderRadius: 5 },
  quote: { fontFamily: serif, fontSize: 18, lineHeight: 26 },
  excerpt: { fontSize: 16, lineHeight: 22 },
  note: { fontFamily: serif, fontStyle: "italic", fontSize: 18, lineHeight: 26 },
  caption: { flex: 1, fontSize: 13, fontVariant: ["tabular-nums"] },
});
