import { useCallback, useEffect, useMemo, useState } from "react";
import { SectionList, StyleSheet, Text, View } from "react-native";
import type { LibraryBook } from "../library/catalog";
import { readShelf } from "../reader/shelfWrites";
import { loadEarlierNotes } from "../search/loadCorpus";
import { booksIn, groupIdeas, inReadingOrder, REST_OF_IDEAS } from "../shared/noteIdeas";
import { sameNote } from "../shared/noteText";
import type { EarlierNote } from "../shared/relatedNotes";
import { useHomeLayout } from "./homeLayout";
import { PageTitle, PaperAction, typeRamp } from "./Paper";
import { NotePeek } from "./reader/NotePeek";
import { OwnNote } from "./reader/OwnNote";
import { Segments } from "./Segments";
import { useSync } from "./sync/SyncProvider";
import { useTheme } from "./ThemeContext";

type Arrangement = "idea" | "book";
const ARRANGEMENTS = [{ id: "idea", label: "By idea" }, { id: "book", label: "By book" }] as const;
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
            {notes?.length ? <Segments options={ARRANGEMENTS} value={by} testPrefix="notes-by" onChange={setBy} /> : null}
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

const styles = StyleSheet.create({
  screen: { flex: 1, alignItems: "center" },
  group: { flexDirection: "row", alignItems: "baseline", gap: 10, marginTop: 26, marginBottom: 11 },
  untitled: { height: 20 },
  name: { flexShrink: 1 },
  card: { marginBottom: 9 },
});
