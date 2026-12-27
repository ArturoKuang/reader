import { useCallback, useEffect, useMemo, useState } from "react";
import { Pressable, SectionList, StyleSheet, Text, View } from "react-native";
import type { LibraryBook } from "../library/catalog";
import { readShelf } from "../reader/shelfWrites";
import { loadEarlierNotes } from "../search/loadCorpus";
import { booksIn, groupIdeas, inReadingOrder, REST_OF_IDEAS } from "../shared/noteIdeas";
import { sameNote } from "../shared/noteText";
import type { EarlierNote } from "../shared/relatedNotes";
import { homeKind, useHomeLayout } from "./homeLayout";
import { PageTitle, PaperAction, typeRamp } from "./Paper";
import { NotePeek } from "./reader/NotePeek";
import { OwnNote } from "./reader/OwnNote";
import { useSync } from "./sync/SyncProvider";
import { useTheme } from "./ThemeContext";

type Arrangement = "idea" | "book";
interface Group {
  title: string;
  detail?: string;
  data: EarlierNote[];
}

/** Everything the reader wrote and every word they kept, from every book. */
export function NotesScreen({ books, active, error, onOpen, onOpenWords }: {
  books: readonly LibraryBook[];
  /** On screen. What changed in the meantime is read when it comes back. */
  active: boolean;
  error?: string | null;
  onOpen: (note: EarlierNote) => void;
  onOpenWords: () => void;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const home = useHomeLayout();
  const [notes, setNotes] = useState<EarlierNote[] | null>(null);
  const [by, setBy] = useState<Arrangement>("idea");
  const [open, setOpen] = useState<EarlierNote | null>(null);

  useEffect(() => {
    if (!active) return;
    let live = true;
    void loadEarlierNotes(books, {
      readShelf, ...(sync ? { mergeShelf: sync.mergeShelf, recordsFor: sync.recordsFor } : {}),
    }).then((found) => { if (live) setNotes(found); }).catch(() => {});
    return () => { live = false; };
  }, [active, books, sync]);

  const everyNote = useCallback(async () => notes ?? [], [notes]);

  const groups = useMemo<Group[]>(() => {
    if (!notes) return [];
    if (by === "idea") {
      const ideas = groupIdeas(notes);
      return ideas.map((idea) => {
        const count = booksIn(idea);
        // "Everything else" says nothing on its own.
        return { title: ideas.length > 1 ? idea.name : idea.name.replace(REST_OF_IDEAS, ""), data: idea.notes, ...(count > 1 ? { detail: `${count} books` } : {}) };
      });
    }
    return books.map((book) => ({ title: book.title, data: inReadingOrder(notes.filter((note) => note.book === book.fingerprint)) }))
      .filter(({ data }) => data.length);
  }, [books, by, notes]);

  return (
    <View testID="notes-screen" style={[styles.screen, { backgroundColor: palette.paper }]}>
      <SectionList
        testID="notes-list"
        sections={groups}
        keyExtractor={(note) => `${note.book}:${note.id}`}
        stickySectionHeadersEnabled={false}
        style={{ width: "100%", maxWidth: home.maxWidth }}
        contentContainerStyle={{ paddingHorizontal: home.gutter, paddingTop: home.top, paddingBottom: home.bottom }}
        ListHeaderComponent={
          <>
            <PageTitle title="Notes">
              {notes?.some((note) => note.word) ? <PaperAction testID="notes-words" label="Words" accessibilityLabel="All kept words" onPress={onOpenWords} /> : null}
            </PageTitle>
            {notes?.length ? <Segments value={by} onChange={setBy} /> : null}
            {error ? <Text accessibilityLiveRegion="polite" style={[typeRamp.body, { color: palette.statusError }]}>{error}</Text> : null}
          </>
        }
        ListEmptyComponent={notes ? (
          <Text testID="notes-empty" style={[typeRamp.body, { color: palette.muted }]}>
            What you write while you read gathers here, next to notes about the same thing from other books. Hold a word or a line in a book to start.
          </Text>
        ) : undefined}
        renderSectionHeader={({ section }) => !section.title ? <View style={styles.untitled} /> : (
          <View style={styles.group}>
            <Text accessibilityRole="header" style={[typeRamp.book, styles.name, { color: palette.ink }]}>{section.title}</Text>
            {section.detail ? <Text style={[typeRamp.meta, { color: palette.muted }]}>{section.detail}</Text> : null}
          </View>
        )}
        renderItem={({ item: note }) => (
          <View style={styles.card}>
            <OwnNote testID={`notes-card-${note.id}`} note={note} lines={8} detail={by === "idea" ? note.bookTitle : passage(note)} onPress={() => setOpen(note)} />
          </View>
        )}
      />
      {open ? (
        <NotePeek note={notes?.find((note) => sameNote(note, open)) ?? open} book="" everyNote={everyNote}
          onOpen={(note) => { setOpen(null); onOpen(note); }} onClose={() => setOpen(null)} />
      ) : null}
    </View>
  );
}

function passage({ quote }: EarlierNote): string | undefined {
  if (!quote) return undefined;
  return quote.length <= 48 ? quote : `${quote.slice(0, 48).replace(/\s+\S*$/, "")}…`;
}

function Segments({ value, onChange }: { value: Arrangement; onChange: (value: Arrangement) => void }) {
  const { palette, isDark } = useTheme();
  const android = homeKind === "android";
  return (
    <View accessibilityRole="tablist" style={[styles.segments, android ? styles.chips : { backgroundColor: palette.subtle }]}>
      {(["idea", "book"] as const).map((id) => {
        const on = value === id;
        return (
          <Pressable key={id} testID={`notes-by-${id}`} accessibilityRole="tab" accessibilityState={{ selected: on }} hitSlop={4}
            onPress={() => onChange(id)}
            style={[styles.segment, android
              ? [styles.chip, on ? { backgroundColor: palette.pill, borderColor: palette.pill } : { borderColor: palette.line }]
              : on && [styles.raised, { backgroundColor: isDark ? palette.pill : palette.paper }]]}>
            <Text style={[typeRamp.label, { color: on ? palette.ink : palette.muted, fontWeight: on ? "600" : "500" }]}>{id === "idea" ? "By idea" : "By book"}</Text>
          </Pressable>
        );
      })}
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1, alignItems: "center" },
  segments: { alignSelf: "flex-start", flexDirection: "row", borderRadius: 99, padding: 3 },
  segment: { paddingHorizontal: 16, minHeight: 38, justifyContent: "center", borderRadius: 99 },
  raised: { elevation: 1, shadowColor: "#000000", shadowOpacity: 0.12, shadowRadius: 3, shadowOffset: { width: 0, height: 1 } },
  chips: { gap: 8, padding: 0 },
  chip: { borderRadius: 8, borderWidth: 1 },
  group: { flexDirection: "row", alignItems: "baseline", gap: 10, marginTop: 26, marginBottom: 11 },
  untitled: { height: 20 },
  name: { flexShrink: 1 },
  card: { marginBottom: 9 },
});
