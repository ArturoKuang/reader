import { useEffect, useRef, useState, type ComponentRef, type ReactNode } from "react";
import { ActivityIndicator, KeyboardAvoidingView, Pressable, ScrollView, StyleSheet, Text, TextInput, View } from "react-native";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { rememberSearch, type BookLine } from "../search/librarySearch";
import type { JumpTo } from "../shared/navigation";
import { ownWords } from "../shared/ownWords";
import type { EarlierNote } from "../shared/relatedNotes";
import { Glass } from "./Glass";
import { PageFade } from "./HomeTabs";
import { floatingBottom, homeKind, useHomeLayout } from "./homeLayout";
import { useLibrarySearch } from "./hooks/useLibrarySearch";
import { Icon } from "./Icon";
import { layout, PageTitle, PaperAction, typeRamp } from "./Paper";
import { OwnNote } from "./reader/OwnNote";
import { ShelfBook } from "./ShelfBook";
import { useTheme } from "./ThemeContext";

const RECENT_KEY = "reader.search.recent";

/** One search: the reader's notes, the words inside their books, and the books themselves. */
export function SearchScreen({ books, active, downloadingId, error, onCancel, onOpen, onOpenNote }: {
  books: readonly LibraryBook[];
  active: boolean;
  downloadingId?: string | null;
  error?: string | null;
  onCancel: () => void;
  onOpen: (book: LibraryBook, jumpTo?: JumpTo) => void;
  onOpenNote: (note: EarlierNote) => void;
}) {
  const { palette } = useTheme();
  const home = useHomeLayout();
  const insets = useSafeAreaInsets();
  const [input, setInput] = useState("");
  const [recent, setRecent] = useState<string[]>([]);
  const field = useRef<ComponentRef<typeof TextInput>>(null);
  const typed = useRef("");
  const { found, unread } = useLibrarySearch(active, books, input);
  const searching = input.trim().length > 0;

  useEffect(() => {
    void AsyncStorage.getItem(RECENT_KEY).then((raw) => {
      const parsed: unknown = raw ? JSON.parse(raw) : [];
      if (Array.isArray(parsed)) setRecent(parsed.filter((item): item is string => typeof item === "string").slice(0, 5));
    }).catch(() => {}); // A broken list is rewritten by the next search.
  }, []);

  // The keyboard comes with the tab, and stays away when the reader comes back to their results.
  useEffect(() => {
    if (!active || typed.current) return;
    // Android gives focus only to a field it has already drawn.
    const drawn = setTimeout(() => field.current?.focus(), 60);
    return () => clearTimeout(drawn);
  }, [active]);

  function open(go: () => void) {
    const next = rememberSearch(recent, input);
    setRecent(next);
    void AsyncStorage.setItem(RECENT_KEY, JSON.stringify(next));
    go();
  }

  function type(value: string) {
    typed.current = value;
    setInput(value);
  }

  function cancel() {
    type("");
    field.current?.blur();
    onCancel();
  }

  const box = (
    <TextInput
      ref={field} testID="search-input" value={input} onChangeText={type} accessibilityLabel="Search books and notes"
      placeholder="Books and notes" placeholderTextColor={palette.muted} selectionColor={palette.rust}
      autoCapitalize="none" autoCorrect={false} returnKeyType="search" clearButtonMode="while-editing"
      style={[styles.input, { color: palette.ink }]}
    />
  );
  const reading = downloadingId ? books.find((book) => book.id === downloadingId) : undefined;
  const nothing = found && !found.notes.length && !found.lines.length && !found.books.length;

  return (
    // The field floats a little closer to the keyboard than to the edge of the phone.
    <KeyboardAvoidingView testID="search-screen" behavior="padding" enabled={homeKind === "iphone"} keyboardVerticalOffset={insets.top - 14} style={{ flex: 1, backgroundColor: palette.paper }}>
      <View style={styles.screen}>
      {homeKind === "iphone" ? null : (
        <View style={[styles.top, { marginTop: homeKind === "ipad" ? home.top : 8, backgroundColor: homeKind === "android" ? palette.bar : palette.subtle }]}>
          {homeKind === "android" ? <PaperAction label="Back to Library" testID="search-cancel" icon="back" iconOnly onPress={cancel} />
            : <View style={styles.glyph}><Icon name="search" size={19} color={palette.muted} /></View>}
          {box}
        </View>
      )}
      <ScrollView
        testID="search-results" keyboardShouldPersistTaps="handled" keyboardDismissMode="on-drag"
        style={[styles.page, { maxWidth: home.maxWidth }]}
        contentContainerStyle={{ paddingHorizontal: home.gutter, paddingTop: homeKind === "iphone" ? home.top : 18, paddingBottom: home.bottom }}
      >
        {homeKind === "iphone" ? <PageTitle title="Search" /> : null}
        {error ? <Text accessibilityLiveRegion="polite" style={[typeRamp.body, { color: palette.statusError }]}>{error}</Text> : null}
        {reading ? (
          <View style={styles.downloading} testID="search-downloading">
            <ActivityIndicator size="small" color={palette.muted} />
            <Text style={[typeRamp.meta, styles.shrink, { color: palette.muted }]}>Downloading {reading.title}…</Text>
          </View>
        ) : null}
        {!searching ? (
          <>
            <Text style={[typeRamp.body, { color: palette.muted }]}>Search titles, your notes, and the text of your books.</Text>
            {recent.length ? (
              <Section title="Recent" testID="search-recent">
                {recent.map((item) => (
                  <Pressable key={item} accessibilityRole="button" accessibilityLabel={`Search for ${item}`} onPress={() => type(item)}
                    style={({ pressed }) => [styles.recent, { borderTopColor: palette.line, opacity: pressed ? 0.6 : 1 }]}>
                    <Text numberOfLines={1} style={[typeRamp.body, { color: palette.ink }]}>{item}</Text>
                  </Pressable>
                ))}
              </Section>
            ) : null}
          </>
        ) : !found ? <ActivityIndicator testID="search-spinner" style={styles.spinner} color={palette.muted} /> : (
          <>
            {nothing ? <Text testID="search-empty" style={[typeRamp.body, { color: palette.muted }]}>Nothing matches “{found.query}.”</Text> : null}
            {found.notes.length ? (
              <Section title="Your notes">
                {found.notes.slice(0, 20).map((note) => (
                  <OwnNote key={`${note.book}:${note.id}`} testID={`search-note-${note.id}`} note={note} detail={note.bookTitle} lines={4} onPress={() => open(() => onOpenNote(note))} />
                ))}
              </Section>
            ) : null}
            {found.lines.length ? (
              <Section title="In your books" tight>
                {found.lines.map((line, index) => <Line key={index} testID={`search-line-${index}`} line={line} onPress={() => open(() => onOpen(line.book, line.jumpTo))} />)}
              </Section>
            ) : null}
            {found.books.length ? (
              <Section title="Books">
                <View style={[styles.shelf, { columnGap: home.gap }]}>
                  {found.books.map((book) => (
                    <ShelfBook key={book.id} testID={`search-book-${book.id}`} book={book} width={home.book} busy={downloadingId === book.id} onPress={() => open(() => onOpen(book))} />
                  ))}
                </View>
              </Section>
            ) : null}
            {unread ? (
              <Text testID="search-scope" style={[typeRamp.meta, styles.scope, { color: palette.muted }]}>
                {unread === 1 ? "One book has" : `${unread} books have`} not been opened here, so only {unread === 1 ? "its title, notes and highlights were" : "their titles, notes and highlights were"} searched.
              </Text>
            ) : null}
          </>
        )}
      </ScrollView>
      {homeKind === "iphone" ? (
        <>
          <PageFade />
          <View style={[styles.floating, { bottom: floatingBottom(insets.bottom) }]}>
            <Glass style={styles.grow}>
              <View style={styles.glyph}><Icon name="search" size={19} color={palette.muted} /></View>
              {box}
            </Glass>
            <Glass style={styles.round}>
              <Pressable testID="search-cancel" accessibilityRole="button" accessibilityLabel="Close search" onPress={cancel} style={styles.close}>
                <Icon name="close" size={20} color={palette.ink} />
              </Pressable>
            </Glass>
          </View>
        </>
      ) : null}
      </View>
    </KeyboardAvoidingView>
  );
}

function Section({ title, tight, testID, children }: { title: string; tight?: boolean; testID?: string; children: ReactNode }) {
  const { palette } = useTheme();
  return (
    <View testID={testID} style={styles.section}>
      <Text accessibilityRole="header" style={[typeRamp.title, { color: palette.ink }]}>{title}</Text>
      <View style={{ gap: tight ? 0 : 9 }}>{children}</View>
    </View>
  );
}

function Line({ line, onPress, testID }: { line: BookLine; onPress: () => void; testID: string }) {
  const { palette, isDark } = useTheme();
  const own = ownWords(isDark);
  return (
    <Pressable testID={testID} accessibilityRole="button" accessibilityHint="Opens the book at this line" onPress={onPress}
      style={({ pressed }) => [styles.line, { borderTopColor: palette.line, opacity: pressed ? 0.6 : 1 }]}>
      <Text style={[typeRamp.passage, styles.quote, { color: palette.ink }]}>
        {line.before}<Text style={{ backgroundColor: own.fill, color: own.ink }}>{line.match}</Text>{line.after}
      </Text>
      <Text numberOfLines={1} style={[typeRamp.meta, { color: palette.muted }]}>{line.book.title}</Text>
    </Pressable>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, alignItems: "center" },
  page: { flex: 1, width: "100%" },
  top: { flexDirection: "row", alignItems: "center", alignSelf: "center", width: "92%", maxWidth: 560, minHeight: 56, borderRadius: 28, paddingHorizontal: 8 },
  glyph: { width: 40, alignItems: "center" },
  input: { flex: 1, minHeight: 48, fontSize: 17, paddingVertical: 0, paddingRight: 14 },
  downloading: { flexDirection: "row", gap: 8, alignItems: "center", paddingVertical: 8 },
  shrink: { flexShrink: 1 },
  spinner: { marginTop: 40 },
  section: { marginBottom: 26, gap: 11 },
  recent: { minHeight: 48, justifyContent: "center", borderTopWidth: layout.hairline },
  line: { paddingVertical: 11, gap: 3, borderTopWidth: layout.hairline },
  quote: { fontSize: 16, lineHeight: 24 },
  shelf: { flexDirection: "row", flexWrap: "wrap", rowGap: 22 },
  scope: { marginTop: 28 },
  floating: { position: "absolute", left: 20, right: 20, flexDirection: "row", alignItems: "center", gap: 10 },
  grow: { flex: 1, flexDirection: "row", alignItems: "center", borderRadius: 25, height: 50 },
  round: { borderRadius: 25 },
  close: { width: 50, height: 50, alignItems: "center", justifyContent: "center" },
});
