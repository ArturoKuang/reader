import { useEffect, useMemo, useRef, useState, type ComponentRef } from "react";
import { ActivityIndicator, Pressable, SectionList, StyleSheet, Text, TextInput, View } from "react-native";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { readShelf } from "../reader/shelfWrites";
import type { SearchEntry } from "../search/corpus";
import {
  accessibilityText,
  filterCounts,
  metaLine,
  noMatchCopy,
  rememberSearch,
  rowText,
  type SearchFilter,
} from "../search/display";
import { loadSearchCorpus } from "../search/loadCorpus";
import { groupByBook, queryTerms, search, type MatchRange, type SearchMatch } from "../search/match";
import { useSync } from "./sync/SyncProvider";
import { useTheme } from "./ThemeProvider";
import { cardPalette, tokens } from "./tokens";
import type { SearchView } from "./navigation";
import { serif } from "./typography";

const DEBOUNCE_MS = 120;
const SPINNER_AFTER_MS = 300;
const RECENT_KEY = "reader.search.recent";

const FILTERS: { id: SearchFilter; label: string }[] = [
  { id: "all", label: "All" },
  { id: "highlight", label: "Highlights" },
  { id: "note", label: "Notes" },
  { id: "word", label: "Words" },
];

interface Section {
  book: LibraryBook;
  data: SearchMatch[];
}

function Marked({ text, ranges, mark, ink }: { text: string; ranges: readonly MatchRange[]; mark: string; ink: string }) {
  const parts: { text: string; on: boolean }[] = [];
  let at = 0;
  for (const [start, end] of ranges) {
    if (start > at) parts.push({ text: text.slice(at, start), on: false });
    parts.push({ text: text.slice(start, end), on: true });
    at = end;
  }
  if (at < text.length) parts.push({ text: text.slice(at), on: false });
  return (
    <Text style={[styles.match, { color: ink }]} numberOfLines={2} ellipsizeMode="tail">
      {parts.map((part, index) => (
        <Text key={index} style={part.on ? [styles.matchOn, { backgroundColor: mark }] : undefined}>
          {part.text}
        </Text>
      ))}
    </Text>
  );
}

export function SearchScreen({
  books,
  downloadingId,
  error,
  onCancel,
  onOpen,
  view,
}: {
  books: readonly LibraryBook[];
  downloadingId?: string | null;
  error?: string | null;
  onCancel: () => void;
  onOpen: (book: LibraryBook, entry: SearchEntry, view: SearchView) => void;
  view?: SearchView;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const colors = useMemo(() => cardPalette(palette.paper), [palette.paper]);
  const [input, setInput] = useState(view?.query ?? "");
  const [query, setQuery] = useState(view?.query ?? "");
  const [filter, setFilter] = useState<SearchFilter>(view?.filter ?? "all");
  const [corpus, setCorpus] = useState<SearchEntry[] | null>(null);
  const [slow, setSlow] = useState(false);
  const [recent, setRecent] = useState<string[]>([]);
  const inputRef = useRef<ComponentRef<typeof TextInput>>(null);

  useEffect(() => {
    let cancelled = false;
    void (async () => {
      const entries = await loadSearchCorpus(books, {
        readShelf,
        ...(sync ? { mergeShelf: sync.mergeShelf, recordsFor: sync.recordsFor } : {}),
      });
      if (!cancelled) setCorpus(entries);
    })();
    return () => {
      cancelled = true;
    };
  }, [books, sync]);

  useEffect(() => {
    void AsyncStorage.getItem(RECENT_KEY).then((raw) => {
      try {
        const parsed: unknown = raw ? JSON.parse(raw) : [];
        if (Array.isArray(parsed)) setRecent(parsed.filter((item): item is string => typeof item === "string").slice(0, 5));
      } catch {
        // Ignore a broken list; it is rewritten on the next search.
      }
    });
  }, []);

  useEffect(() => {
    const timer = setTimeout(() => setQuery(input), DEBOUNCE_MS);
    return () => clearTimeout(timer);
  }, [input]);

  const searching = queryTerms(query).length > 0;
  const waiting = searching && corpus === null;
  useEffect(() => {
    if (!waiting) return;
    const timer = setTimeout(() => setSlow(true), SPINNER_AFTER_MS);
    return () => {
      clearTimeout(timer);
      setSlow(false);
    };
  }, [waiting]);

  const entries = useMemo(() => new Map((corpus ?? []).map((entry) => [`${entry.kind}:${entry.bookId}:${entry.id}`, entry])), [corpus]);
  const matches = useMemo(() => (corpus && searching ? search(corpus, query) : []), [corpus, query, searching]);
  const counts = useMemo(() => filterCounts(matches), [matches]);
  const sections = useMemo<Section[]>(() => {
    const visible = filter === "all" ? matches : matches.filter((match) => match.record.kind === filter);
    const byId = new Map(books.map((book) => [book.id, book]));
    return groupByBook(visible, books).map((group) => ({ book: byId.get(group.book.id)!, data: group.matches }));
  }, [books, filter, matches]);

  function open(book: LibraryBook, match: SearchMatch) {
    const entry = entries.get(`${match.record.kind}:${match.record.bookId}:${match.record.id}`);
    if (!entry) return;
    const next = rememberSearch(recent, query);
    setRecent(next);
    void AsyncStorage.setItem(RECENT_KEY, JSON.stringify(next));
    onOpen(book, entry, { query, filter });
  }

  function pickRecent(value: string) {
    setInput(value);
    setQuery(value);
    inputRef.current?.focus();
  }

  const downloading = downloadingId ? books.find((book) => book.id === downloadingId) : undefined;

  return (
    <View style={[styles.screen, { backgroundColor: palette.canvas }]} testID="search-screen">
      <View style={[styles.bar, { borderBottomColor: palette.line }]}>
        <TextInput
          ref={inputRef}
          testID="search-input"
          value={input}
          onChangeText={setInput}
          autoFocus={!view}
          autoCorrect={false}
          autoCapitalize="none"
          clearButtonMode="while-editing"
          returnKeyType="search"
          placeholder="Search highlights, notes and words"
          placeholderTextColor={palette.muted}
          accessibilityLabel="Search highlights, notes and words"
          style={[styles.input, { backgroundColor: palette.subtle, color: palette.ink }]}
        />
        <Pressable testID="search-cancel" onPress={onCancel} style={styles.cancel} accessibilityRole="button">
          <Text style={[styles.cancelLabel, { color: palette.accent }]}>Cancel</Text>
        </Pressable>
      </View>
      {searching ? (
        <View style={styles.chips} accessibilityRole="tablist">
          {FILTERS.map((entry) => {
            const on = filter === entry.id;
            const count = counts[entry.id];
            return (
              <Pressable
                key={entry.id}
                testID={`search-filter-${entry.id}`}
                onPress={() => setFilter(entry.id)}
                accessibilityRole="tab"
                accessibilityState={{ selected: on }}
                accessibilityLabel={`${entry.label} ${count}`}
                style={[styles.chip, { borderBottomColor: on ? palette.accent : "transparent" }]}
              >
                <Text style={[styles.chipLabel, { color: on ? palette.accent : palette.inkSecondary }]}>
                  {entry.label} {count}
                </Text>
              </Pressable>
            );
          })}
        </View>
      ) : null}
      {error ? <Text style={[styles.error, { color: palette.statusError }]}>{error}</Text> : null}
      {downloading ? (
        <View style={styles.downloading} testID="search-downloading">
          <ActivityIndicator size="small" />
          <Text style={[styles.caption, { color: palette.muted }]}>Downloading {downloading.title}…</Text>
        </View>
      ) : null}
      {!searching ? (
        recent.length > 0 ? (
          <View testID="search-recent">
            <Text style={[styles.sectionTitle, { color: palette.inkSecondary }]}>Recent</Text>
            {recent.map((item) => (
              <Pressable key={item} onPress={() => pickRecent(item)} style={[styles.recent, { borderBottomColor: palette.line }]} accessibilityRole="button">
                <Text style={[styles.recentLabel, { color: palette.ink }]} numberOfLines={1}>
                  {item}
                </Text>
              </Pressable>
            ))}
          </View>
        ) : null
      ) : waiting ? (
        slow ? <ActivityIndicator style={styles.spinner} testID="search-spinner" /> : null
      ) : sections.length === 0 ? (
        <Text style={[styles.empty, { color: palette.inkSecondary }]} testID="search-empty">
          {counts.all === 0 ? noMatchCopy(query) : `No ${filter === "word" ? "words" : `${filter}s`} match “${query.trim()}”.`}
        </Text>
      ) : (
        <SectionList
          testID="search-results"
          sections={sections}
          keyExtractor={(match) => `${match.record.kind}:${match.record.bookId}:${match.record.id}`}
          keyboardShouldPersistTaps="handled"
          keyboardDismissMode="on-drag"
          stickySectionHeadersEnabled={false}
          contentContainerStyle={{ paddingBottom: Math.max(insets.bottom, 16) }}
          renderSectionHeader={({ section }) => (
            <Text style={[styles.sectionTitle, { color: palette.inkSecondary }]} numberOfLines={1} accessibilityRole="header">
              {section.book.title}
            </Text>
          )}
          renderItem={({ item: match, section }) => {
            const entry = entries.get(`${match.record.kind}:${match.record.bookId}:${match.record.id}`);
            const shown = rowText(match);
            const word = match.record.kind === "word";
            const color = tokens.highlight.palette.find((swatch) => swatch.id === entry?.color)?.hex
              ?? (word ? colors.wordEdge : colors.noteEdge);
            return (
              <Pressable
                testID={`search-result-${match.record.kind}-${match.record.id}`}
                onPress={() => open(section.book, match)}
                accessibilityRole="button"
                accessibilityLabel={entry ? accessibilityText(entry, shown.text, section.book.title) : shown.text}
                style={[styles.row, { backgroundColor: palette.paper, borderBottomColor: palette.line }]}
              >
                <View style={[styles.colorBar, { backgroundColor: color }]} />
                <View style={styles.body}>
                  <Marked text={shown.text} ranges={shown.ranges} ink={colors.ink} mark={word ? colors.wordMark : colors.noteMark} />
                  {entry ? <Text style={[styles.caption, { color: palette.muted }]}>{metaLine(entry)}</Text> : null}
                </View>
              </Pressable>
            );
          }}
        />
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, backgroundColor: tokens.canvas },
  bar: {
    flexDirection: "row",
    alignItems: "center",
    gap: tokens.space[2],
    paddingLeft: 14,
    paddingRight: 6,
    paddingVertical: tokens.space[2],
    borderBottomWidth: 1,
    borderBottomColor: tokens.line,
  },
  input: {
    flex: 1,
    minHeight: 44,
    borderRadius: 10,
    paddingHorizontal: 12,
    paddingVertical: 8,
    backgroundColor: tokens.line,
    color: tokens.ink,
    fontSize: 16,
  },
  cancel: { minHeight: tokens.touchTarget, minWidth: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 8 },
  cancelLabel: { color: tokens.accent, fontSize: 16 },
  chips: { flexDirection: "row", flexWrap: "wrap", gap: 12, paddingHorizontal: 16 },
  chip: { minHeight: 44, minWidth: 44, borderBottomWidth: 3, justifyContent: "center", alignItems: "center" },
  chipLabel: { fontSize: 14, fontWeight: "600" },
  sectionTitle: {
    color: tokens.muted,
    fontSize: 12,
    fontWeight: "600",
    paddingHorizontal: 14,
    paddingTop: tokens.space[3],
    paddingBottom: tokens.space[1],
  },
  row: {
    flexDirection: "row",
    gap: 10,
    minHeight: tokens.touchTarget,
    paddingHorizontal: 14,
    paddingVertical: 10,
    borderBottomWidth: 1,
    borderBottomColor: tokens.line,
  },
  colorBar: { width: 4, borderRadius: tokens.radius.highlightBar },
  body: { flex: 1, gap: 4 },
  match: { fontFamily: serif, fontSize: 18, lineHeight: 26 },
  matchOn: { textDecorationLine: "underline" },
  caption: { fontSize: 13 },
  recent: { minHeight: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 14, borderBottomWidth: 1, borderBottomColor: tokens.line },
  recentLabel: { fontSize: 15, color: tokens.ink },
  empty: {
    color: tokens.muted,
    fontSize: tokens.type.caption.size,
    lineHeight: tokens.type.caption.lineHeight,
    paddingHorizontal: 14,
    paddingTop: tokens.space[4],
  },
  error: { color: "#EB5757", paddingHorizontal: 14, paddingTop: 8 },
  downloading: { flexDirection: "row", alignItems: "center", gap: 8, paddingHorizontal: 14, paddingTop: 8 },
  spinner: { marginTop: tokens.space[4] },
});
