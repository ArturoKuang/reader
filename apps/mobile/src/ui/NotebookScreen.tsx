import { Icon } from "./Icon";
import { useListPosition } from "./useListPosition";
import { useEffect, useMemo, useRef, useState } from "react";
import { Pressable, ScrollView, Share, StyleSheet, Text, View, useWindowDimensions } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { HighlightRecord, NoteRecord, WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { buildNotebookItems, filterNotebook, notebookCounts, type NotebookItem, type NotebookTab } from "../notebook/items";
import {
  cardKey,
  enrollInReview,
  removeFromReview,
  reviewMembership,
  setReviewPaused,
  type ReviewMembership,
} from "../notebook/learningStore";
import { queueShelfWrite, readShelf } from "../reader/shelfWrites";
import { exportAnnotationsMarkdown } from "../shared/exportMarkdown";
import { serializeShelf } from "../shared/shelf";
import { exportWordsMarkdown, removeWord, toggleWordLearned, type WordFilterOption } from "../shared/words";
import { resolveBookAnnotations } from "../sync/bookAnnotations";
import { ConflictCard } from "./sync/ConflictCard";
import { useSync } from "./sync/SyncProvider";
import { useTheme } from "./ThemeProvider";
import { ownWords } from "../shared/ownWords";
import { tokens } from "./tokens";
import { WordBubble, WordFilters, useExpandedWords } from "./WordBubble";
import { layout, PaperAction, PaperField, PaperHeader, SectionLabel, typeRamp } from "./Paper";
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
  const { palette, isDark } = useTheme();
  const insets = useSafeAreaInsets();
  const { width, height, fontScale } = useWindowDimensions();
  // At large text sizes the title and tabs can fill a short screen by
  // themselves. Keep the book name and let the tabs use the full width.
  const compact = height / fontScale < 490 || width / fontScale < 238;
  const narrow = width / fontScale < 175;
  const { expanded, toggle } = useExpandedWords(view?.expanded);
  const [items, setItems] = useState<NotebookItem[]>([]);
  const [highlights, setHighlights] = useState<HighlightRecord[]>([]);
  const [notes, setNotes] = useState<NoteRecord[]>([]);
  const [words, setWords] = useState<WordRecord[]>([]);
  const [reviewCards, setReviewCards] = useState<ReviewMembership | null>({});
  const [failedReview, setFailedReview] = useState<string | null>(null);
  const [changingReview, setChangingReview] = useState(false);
  const reviewPending = useRef(false);
  const [tab, setTab] = useState<NotebookTab>(view?.tab ?? "highlights");
  const [query, setQuery] = useState(view?.query ?? "");
  const [colorFilter, setColorFilter] = useState<number | null>(view?.colorFilter ?? null);
  const [sortOrder, setSortOrder] = useState<SortOrder>(view?.sortOrder ?? "page");
  const [showPassages, setShowPassages] = useState(view?.showPassages ?? false);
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
      const cards = await reviewMembership({ book, notes: resolved.notes, words: resolved.words }).catch(() => null);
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
        setReviewCards(cards);
      }
    })();
    return () => {
      cancelled = true;
    };
  }, [book, sync, sync?.isPaired, sync?.status.lastSyncedAt]);

  const counts = useMemo(() => notebookCounts(items), [items]);
  const chapters = useMemo(() => {
    const map = new Map<string, string>();
    for (const entry of [...highlights, ...notes]) {
      if (entry.section?.trim()) map.set(entry.id, entry.section.trim());
    }
    return map;
  }, [highlights, notes]);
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
    onJump(jump, { tab, query, colorFilter, sortOrder, wordFilter, showPassages, expanded, scrollY: position.current() });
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

  async function handleToggleReview(itemId: string, itemKind: "note" | "word") {
    if (!reviewCards || reviewPending.current) return;
    const key = cardKey(book.fingerprint, itemId);
    reviewPending.current = true;
    setChangingReview(true);
    setFailedReview(null);
    try {
      const status = reviewCards[key];
      if (status === "book" || status === "paused") {
        await setReviewPaused(key, status === "book");
        setReviewCards(await reviewMembership({ book, notes, words }).catch(() => null));
      } else if (status === "local") {
        await removeFromReview(book.fingerprint, itemId);
        setReviewCards((current) => {
          const next = { ...current };
          delete next[key];
          return next;
        });
      } else {
        await enrollInReview(book.fingerprint, itemId, itemKind);
        setReviewCards((current) => ({ ...current, [key]: "local" }));
      }
    } catch {
      setFailedReview(key);
    } finally {
      reviewPending.current = false;
      setChangingReview(false);
    }
  }

  function reviewAction(itemId: string, kind: "note" | "word", text: string) {
    if (!reviewCards) return null;
    const key = cardKey(book.fingerprint, itemId);
    const status = reviewCards[key];
    const enrolled = status === "local" || status === "book";
    const label = status === "book" ? "In review · Pause here"
      : status === "paused" ? "Resume review here"
      : status === "local" ? "In review · Take out"
      : "Bring back in 3 days";
    const item = text.trim().replace(/\s+/g, " ").slice(0, 70);
    return (
      <>
        <Pressable
          testID={`notebook-review-${kind}-${itemId}`}
          accessibilityRole="button"
          accessibilityLabel={`${label}, ${kind}, ${item}`}
          accessibilityHint={status === "book" || status === "paused" ? "Changes reviews only on this device" : undefined}
          accessibilityState={{ selected: enrolled, disabled: changingReview }}
          disabled={changingReview}
          onPress={() => void handleToggleReview(itemId, kind)}
          style={({ pressed }) => [styles.reviewToggle, { opacity: pressed ? 0.55 : 1 }]}
        >
          <Icon name={enrolled ? "check" : "add"} size={16} color={enrolled ? palette.rust : palette.muted} />
          <Text style={[typeRamp.label, { flexShrink: 1, color: enrolled ? palette.ink : palette.muted }]}>{label}</Text>
        </Pressable>
        {failedReview === key ? (
          <Text accessibilityRole="alert" style={[typeRamp.meta, { color: palette.statusError }]}>
            Couldn’t save this change. Please try again.
          </Text>
        ) : null}
      </>
    );
  }

  const filtered = !!query.trim() || (tab === "highlights" && colorFilter !== null)
    || (tab === "words" && wordFilter !== "all");
  const showExcerpt = showPassages || !!query.trim();

  return (
    <View style={[styles.screen, { backgroundColor: palette.paper }]} testID="notebook-screen">
      <View style={styles.column}>
        <PaperHeader
          title={book.title}
          compact={compact}
          backTestID="notebook-back"
          onBack={onBack}
          trailing={items.length > 0 && (
            <PaperAction testID="notebook-export" label="Export as Markdown" icon="share" iconOnly onPress={handleExport} />
          )}
        />
        <View style={[styles.tabs, narrow && { columnGap: 10 }]} accessibilityRole="tablist">
          {TABS.map((entry) => {
            const active = tab === entry.id;
            return (
              <Pressable
                key={entry.id}
                testID={`notebook-tab-${entry.id}`}
                onPress={() => { position.top(); setTab(entry.id); }}
                accessibilityRole="tab"
                accessibilityLabel={`${entry.label} ${counts[entry.id]}`}
                accessibilityState={{ selected: active }}
                style={[styles.tab, { borderBottomColor: active ? palette.rust : "transparent" }]}
              >
                <Text style={[compact ? typeRamp.label : styles.tabLabel, { color: active ? palette.ink : palette.muted }]}>
                  {entry.label}
                  {active && !narrow ? <Text style={[compact ? typeRamp.meta : typeRamp.folio, { color: palette.rust }]}> {counts[entry.id]}</Text> : null}
                </Text>
              </Pressable>
            );
          })}
        </View>
        {!reviewCards && tab !== "highlights" ? (
          <View style={styles.entry}>
            <Text accessibilityRole="alert" style={[typeRamp.meta, { color: palette.statusError }]}>
              Couldn’t open your review.
            </Text>
            <PaperAction label="Try again" onPress={() => void reviewMembership({ book, notes, words })
              .then(setReviewCards).catch(() => setReviewCards(null))} />
          </View>
        ) : null}
        <ScrollView
          {...position.scrollProps}
          testID="notebook-list"
          automaticallyAdjustKeyboardInsets
          keyboardShouldPersistTaps="handled"
          keyboardDismissMode="on-drag"
          contentContainerStyle={{ paddingBottom: Math.max(insets.bottom, 16) }}
        >
          <View style={[styles.tools, { borderBottomColor: palette.line }]}>
            <View style={styles.searchRow}>
              <View style={styles.search}>
                <PaperField
                  testID="notebook-search"
                  accessibilityLabel="Filter notebook entries"
                  placeholder={narrow ? `Search ${counts[tab]} ${counts[tab] === 1 ? tab.slice(0, -1) : tab}` : `Search ${tab}`}
                  value={query}
                  onChangeText={setQuery}
                />
              </View>
              {tab === "highlights" ? (
                <PaperAction
                  testID="notebook-sort-toggle"
                  label={sortOrder === "page" ? "By page" : "Recent"}
                  accessibilityLabel={sortOrder === "page" ? "By page, sort by recent" : "Recent, sort by page"}
                  icon="sort"
                  onPress={() => setSortOrder((prev) => (prev === "page" ? "recent" : "page"))}
                />
              ) : tab === "notes" && !query.trim() && notes.some((note) => note.quote) ? (
                <PaperAction
                  testID="notebook-show-passages"
                  label={showPassages ? "Hide passages" : "Show passages"}
                  selected={showPassages}
                  onPress={() => setShowPassages(!showPassages)}
                />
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
                  style={styles.colorTarget}
                >
                  <Text style={[typeRamp.label, { color: colorFilter === null ? palette.accent : palette.muted }]}>All</Text>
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
                      <View style={[styles.dot, { backgroundColor: swatch.hex, borderColor: on ? palette.ink : palette.line }]}>
                        {on ? <Icon name="check" color="#131C18" size={16} /> : null}
                      </View>
                    </Pressable>
                  );
                })}
              </View>
            ) : tab === "words" ? (
              <WordFilters filter={wordFilter} onChange={setWordFilter} inNotebook />
            ) : <View style={styles.noteTools} />}
          </View>

          {visible.length === 0 ? (
            <Text style={[styles.empty, { color: palette.inkSecondary }]}>
              {filtered ? "No entries match your filter."
                : tab === "words" ? "Hold a word while reading, see what it means, and tap Keep meaning."
                : tab === "notes" ? "Hold some text to write a note about it, or add a page note."
                : "Hold some text, then choose a color under More."}
            </Text>
          ) : (
            visible.map((item, index) => {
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
                      review={reviewAction(item.id, "word", word.word)}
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
              const chapter = chapters.get(item.id);
              const chapterStart = chapter && (index === 0 || chapters.get(visible[index - 1].id) !== chapter);
              const caption = [item.locationLabel, swatch?.name].filter(Boolean).join(" · ") || "Page note";
              const excerpt = notesTab ? (showExcerpt ? item.quote : undefined) : item.note;
              const writing = notesTab ? item.note : item.quote;
              const location = item.locationLabel !== chapter ? item.locationLabel : undefined;
              return (
                <View key={`${item.tab}-${item.id}`} style={[styles.entry, styles.divider, { borderBottomColor: palette.line }]}>
                  {chapterStart ? <View style={styles.chapter}><SectionLabel>{chapter}</SectionLabel></View> : null}
                  {item.conflict ? <ConflictCard conflict={item.conflict} /> : null}
                  <Pressable
                    testID={`notebook-item-${item.id}`}
                    accessibilityRole="button"
                    accessibilityLabel={[caption, writing, excerpt].filter(Boolean).join(", ")}
                    accessibilityHint="Open this passage in the book"
                    onPress={() => {
                      const locator = passageLocator(book.format, item.page, item.cfi);
                      jumpToSource(locator ? { highlightId: item.id, locator } : { highlightId: item.id });
                    }}
                    style={({ pressed }) => [styles.row, notesTab && { paddingBottom: 3 }, { opacity: pressed ? 0.64 : 1 }]}
                  >
                    {!notesTab && swatch ? (
                      <View style={[styles.swatch, { backgroundColor: swatch.hex, borderColor: palette.line }]} />
                    ) : null}
                    <View style={styles.writing}>
                      {compact && location ? <Text style={[typeRamp.meta, { color: palette.muted }]}>{location}</Text> : null}
                      <Text style={[typeRamp.passage, { color: palette.ink }]}>{writing}</Text>
                      {excerpt ? (
                        <Text style={[styles.excerpt, { color: notesTab ? palette.inkSecondary : ownWords(isDark).muted }]}>
                          {excerpt}
                        </Text>
                      ) : null}
                    </View>
                    {!compact && location ? (
                      <Text style={[styles.page, { color: palette.muted }]}>{location}</Text>
                    ) : null}
                  </Pressable>
                  {notesTab ? reviewAction(item.id, "note", writing ?? caption) : null}
                </View>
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
  tabs: {
    flexDirection: "row", flexWrap: "wrap", columnGap: 16, alignItems: "baseline",
    paddingHorizontal: layout.gutter, paddingBottom: layout.gap,
  },
  tab: { minWidth: layout.target, maxWidth: "100%", minHeight: 46, justifyContent: "center", borderBottomWidth: 1.5 },
  tabLabel: typeRamp.title,
  tools: { marginHorizontal: layout.gutter, marginBottom: 4, borderBottomWidth: layout.hairline },
  searchRow: { flexDirection: "row", alignItems: "center", flexWrap: "wrap", columnGap: 12 },
  search: { flex: 1, minWidth: 152 },
  colorDots: { flexDirection: "row", justifyContent: "space-between", flexWrap: "wrap", alignItems: "center", marginHorizontal: -16 },
  colorTarget: { width: layout.target, height: layout.target, alignItems: "center", justifyContent: "center" },
  dot: { width: 22, height: 22, borderRadius: 11, borderWidth: 1, alignItems: "center", justifyContent: "center" },
  noteTools: { height: layout.gap },
  empty: { ...typeRamp.body, marginHorizontal: layout.gutter, marginTop: 20 },
  entry: { marginHorizontal: layout.gutter },
  divider: { borderBottomWidth: layout.hairline },
  chapter: { marginTop: 20 },
  row: {
    flexDirection: "row", gap: 10, alignItems: "flex-start", paddingVertical: 13,
    minHeight: layout.target,
  },
  swatch: { width: 10, height: 10, borderRadius: 5, borderWidth: layout.hairline, marginTop: 8 },
  writing: { flex: 1, gap: 6 },
  page: { ...typeRamp.meta, textAlign: "right", maxWidth: "28%", marginTop: 4, fontVariant: ["tabular-nums"] },
  excerpt: typeRamp.body,
  reviewToggle: {
    flexDirection: "row", alignItems: "center", gap: 5, maxWidth: "100%",
    alignSelf: "flex-start", minHeight: layout.target, paddingVertical: 6,
  },
});
