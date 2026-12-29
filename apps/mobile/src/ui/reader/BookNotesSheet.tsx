import { StyleSheet, Text, View } from "react-native";
import { inReadingOrder } from "../../shared/noteIdeas";
import type { EarlierNote } from "../../shared/relatedNotes";
import { PaperAction, typeRamp } from "../Paper";
import { PaperSheet } from "../PaperSheet";
import { useTheme } from "../ThemeContext";
import { OwnNote } from "./OwnNote";

/** What the reader wrote and kept in the open book, in the order of its pages. */
export function BookNotesSheet({ notes, onOpen, onWrite, onNotebook, onAllNotes, onClose }: {
  notes: readonly EarlierNote[];
  onOpen: (note: EarlierNote) => void;
  /** Writes about the whole page. */
  onWrite: () => void;
  /** Everything saved in this book, highlights too, to filter, share or remove. */
  onNotebook: () => void;
  onAllNotes?: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  return (
    <PaperSheet name="notes" title="Notes in this book" onClose={onClose}
      actions={<PaperAction testID="reader-page-note" icon="note" iconOnly color={palette.ink} label="Write about this page" onPress={onWrite} />}
      footer={
        <View style={[styles.links, { borderTopColor: palette.grip }]}>
          <View style={styles.link}>
            <PaperAction testID="reader-notebook" icon="notebook" color={palette.ink} label="Notebook"
              accessibilityLabel="Notebook, highlights, notes and words in this book" onPress={onNotebook} />
          </View>
          {onAllNotes && (
            <View style={styles.link}>
              <PaperAction testID="reader-all-notes" color={palette.ink} label="All notes"
                accessibilityLabel="All notes across books" onPress={onAllNotes} />
            </View>
          )}
        </View>
      }
    >
      {notes.length ? inReadingOrder(notes).map((note) => (
        <OwnNote key={note.id} testID={`reader-note-${note.id}`} note={note} lines={5} detail={about(note)} onPress={() => onOpen(note)} />
      )) : (
        <Text style={[typeRamp.body, { color: palette.muted }]}>No notes yet. Hold a word or a line in the book to start.</Text>
      )}
    </PaperSheet>
  );
}

const styles = StyleSheet.create({
  links: { borderTopWidth: StyleSheet.hairlineWidth, flexDirection: "row", flexWrap: "wrap", columnGap: 8 },
  link: { flexGrow: 1, flexShrink: 1 },
});

/** The words a note is about, or the page. */
function about({ quote, page, section }: EarlierNote): string | undefined {
  if (!quote) return page ? `Page ${page}` : section;
  return quote.length <= 60 ? quote : `${quote.slice(0, 60).replace(/\s+\S*$/, "")}…`;
}
