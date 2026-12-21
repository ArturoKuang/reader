import { useEffect, useMemo, useRef, useState, type ComponentRef } from "react";
import { ActivityIndicator, Pressable, ScrollView, SectionList, StyleSheet, Text, TextInput, View } from "react-native";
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
import { Icon } from "./Icon";
import { layout, PaperField, PaperHeader, SectionLabel, typeRamp } from "./Paper";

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
    <Text style={[typeRamp.passage, { color: ink }]} numberOfLines={3} ellipsizeMode="tail">
      {parts.map((part, index) => (
        <Text key={index} style={part.on ? { backgroundColor: mark, textDecorationLine: "underline" } : undefined}>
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

  const suggestions = useMemo(() => {
    const saved = (corpus ?? []).filter((entry) => entry.kind === "word" && entry.fields[0])
      .sort((a, b) => (b.at ?? "").localeCompare(a.at ?? ""));
    return Array.from(new Set(saved.map((entry) => entry.fields[0]))).filter((term) => !recent.includes(term)).slice(0, 4);
  }, [corpus, recent]);

  return (
    <View style={[styles.screen, { backgroundColor: palette.paper }]} testID="search-screen">
      <View style={styles.column}>
        <PaperHeader title="Search" backLabel="Back to Library" backTestID="search-cancel" onBack={onCancel} />
        <View style={styles.field}>
          <PaperField
            ref={inputRef}
            testID="search-input"
            value={input}
            onChangeText={setInput}
            autoFocus={!view}
            returnKeyType="search"
            placeholder="Search highlights, notes and words"
            accessibilityLabel="Search highlights, notes and words"
          />
        </View>
        {searching ? (
          <View style={[styles.tabs, { borderBottomColor: palette.line }]} accessibilityRole="tablist">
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
                  style={[styles.tab, { borderBottomColor: on ? palette.rust : "transparent" }]}
                >
                  <Text style={[typeRamp.label, { color: on ? palette.ink : palette.muted, fontWeight: on ? "600" : "400" }]}>
                    {entry.label}<Text style={[typeRamp.folio, { color: on ? palette.rust : palette.muted }]}> {count}</Text>
                  </Text>
                </Pressable>
              );
            })}
          </View>
        ) : null}
        {error ? <Text accessibilityLiveRegion="polite" style={[styles.message, { color: palette.statusError }]}>{error}</Text> : null}
        {downloading ? (
          <View style={styles.downloading} testID="search-downloading">
            <ActivityIndicator size="small" color={palette.accent} />
            <Text style={[typeRamp.meta, { color: palette.muted, flex: 1 }]}>Downloading {downloading.title}…</Text>
          </View>
        ) : null}
        {!searching ? (
          <ScrollView
            automaticallyAdjustKeyboardInsets
            keyboardShouldPersistTaps="handled"
            keyboardDismissMode="on-drag"
            contentContainerStyle={{ paddingBottom: Math.max(insets.bottom, 16) }}
          >
            {[
              { id: "recent", title: "Recent searches", terms: recent },
              { id: "saved", title: "Saved words", terms: suggestions },
            ].map((group) => group.terms.length ? (
              <View key={group.id} testID={`search-${group.id}`} style={styles.group}>
                <SectionLabel>{group.title}</SectionLabel>
                {group.terms.map((item) => (
                  <Pressable
                    key={item}
                    onPress={() => pickRecent(item)}
                    accessibilityRole="button"
                    accessibilityLabel={`Search for ${item}`}
                    style={({ pressed }) => [styles.term, { borderBottomColor: palette.line, opacity: pressed ? 0.65 : 1 }]}
                  >
                    <Text style={[typeRamp.passage, { color: palette.ink, flex: 1 }]} numberOfLines={1}>{item}</Text>
                    <Icon name="search" size={16} color={palette.muted} />
                  </Pressable>
                ))}
              </View>
            ) : null)}
            {corpus && !recent.length && !suggestions.length ? (
              <Text style={[styles.message, { color: palette.muted }]}>
                Search the passages you’ve highlighted and notes you’ve written across your library.
              </Text>
            ) : null}
          </ScrollView>
        ) : waiting ? (
          slow ? <ActivityIndicator style={styles.spinner} color={palette.accent} testID="search-spinner" /> : null
        ) : sections.length === 0 ? (
          <Text style={[styles.message, { color: palette.inkSecondary }]} testID="search-empty">
            {counts.all === 0 ? noMatchCopy(query) : `No ${filter === "word" ? "words" : `${filter}s`} match “${query.trim()}”.`}
          </Text>
        ) : (
          <SectionList
            testID="search-results"
            sections={sections}
            keyExtractor={(match) => `${match.record.kind}:${match.record.bookId}:${match.record.id}`}
            automaticallyAdjustKeyboardInsets
            keyboardShouldPersistTaps="handled"
            keyboardDismissMode="on-drag"
            stickySectionHeadersEnabled={false}
            contentContainerStyle={{ paddingHorizontal: layout.gutter, paddingBottom: Math.max(insets.bottom, 16) }}
            renderSectionHeader={({ section }) => (
              <Text style={[styles.sectionTitle, { color: palette.rust }]} numberOfLines={2} accessibilityRole="header">
                {section.book.title}
              </Text>
            )}
            renderItem={({ item: match, section }) => {
              const entry = entries.get(`${match.record.kind}:${match.record.bookId}:${match.record.id}`);
              const shown = rowText(match);
              const word = match.record.kind === "word";
              const color = tokens.highlight.palette.find((swatch) => swatch.id === entry?.color)?.hex;
              return (
                <Pressable
                  testID={`search-result-${match.record.kind}-${match.record.id}`}
                  onPress={() => open(section.book, match)}
                  accessibilityRole="button"
                  accessibilityLabel={entry ? accessibilityText(entry, shown.text, section.book.title) : shown.text}
                  style={({ pressed }) => [styles.row, { borderBottomColor: palette.line, opacity: pressed ? 0.65 : 1 }]}
                >
                  <Marked text={shown.text} ranges={shown.ranges} ink={colors.ink} mark={word ? colors.wordMark : colors.noteMark} />
                  {entry ? (
                    <View style={styles.caption}>
                      {color ? <View style={[styles.swatch, { backgroundColor: color, borderColor: palette.line }]} /> : null}
                      <Text style={[typeRamp.meta, { color: palette.muted, flex: 1 }]}>{metaLine(entry)}</Text>
                    </View>
                  ) : null}
                </Pressable>
              );
            }}
          />
        )}
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, alignItems: "center" },
  column: { flex: 1, width: "100%", maxWidth: layout.maxWidth },
  field: { marginHorizontal: layout.gutter, marginTop: 8 },
  tabs: {
    marginHorizontal: layout.gutter, borderBottomWidth: layout.hairline, flexDirection: "row",
    flexWrap: "wrap", justifyContent: "space-between", columnGap: 8,
  },
  tab: { minWidth: layout.target, minHeight: 48, alignItems: "center", justifyContent: "center", borderBottomWidth: 1.5 },
  message: { ...typeRamp.body, marginTop: 20, marginHorizontal: layout.gutter },
  group: { marginTop: 22, marginHorizontal: layout.gutter },
  term: { flexDirection: "row", gap: 12, alignItems: "center", minHeight: 53, borderBottomWidth: layout.hairline },
  spinner: { marginTop: 40 },
  downloading: { marginHorizontal: layout.gutter, flexDirection: "row", gap: 8, alignItems: "center", paddingVertical: 8 },
  sectionTitle: { ...typeRamp.kicker, marginTop: 24, marginBottom: 2 },
  row: { paddingVertical: layout.gap, gap: 6, minHeight: layout.target, borderBottomWidth: layout.hairline },
  caption: { flexDirection: "row", alignItems: "center", gap: 6 },
  swatch: { width: 9, height: 9, borderRadius: 5, borderWidth: layout.hairline },
});
