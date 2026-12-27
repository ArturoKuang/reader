import { StyleSheet, Text, View } from "react-native";
import { ownWords } from "../../shared/cardPalette";
import { placeOf, type RelatedNote } from "../../shared/relatedNotes";
import { layout, PaperAction, typeRamp } from "../Paper";
import { PaperSheet } from "../PaperSheet";
import { useTheme } from "../ThemeContext";

/** An earlier note with the passage it came from, before deciding to go there. */
export function NotePeek({ found, book, onOpen, onClose }: {
  found: RelatedNote;
  /** The open book's fingerprint. */
  book: string;
  onOpen: () => void;
  onClose: () => void;
}) {
  const { palette, resolved } = useTheme();
  const colors = ownWords(resolved === "dark");
  const { note } = found;
  const here = note.book === book;
  return (
    <PaperSheet name="note-peek" title={note.word ? "Your word" : "Your note"} visible onClose={onClose}>
      <View style={[styles.own, note.word ? { borderWidth: 1.5, borderColor: colors.line } : { backgroundColor: colors.fill }]}>
        {note.question ? <Text style={[typeRamp.meta, { color: colors.muted }]}>{note.question}</Text> : null}
        <Text selectable style={[typeRamp.body, { color: note.word ? palette.ink : colors.ink }]}>
          {note.word ? <Text style={styles.word}>{note.word}: </Text> : null}{note.body}
        </Text>
      </View>
      <Text style={[typeRamp.passage, { color: palette.ink }]}>{note.quote}</Text>
      <Text style={[typeRamp.meta, { color: palette.muted }]}>
        {here ? placeOf(note, book) : [note.bookTitle, note.page ? `page ${note.page}` : note.section].filter(Boolean).join(", ")}
      </Text>
      <View style={styles.actions}>
        <PaperAction testID="note-peek-open" label={here ? "Go to this line" : "Open the book here"} icon="arrow" onPress={onOpen} />
      </View>
    </PaperSheet>
  );
}

const styles = StyleSheet.create({
  own: { borderRadius: layout.radius, paddingHorizontal: 14, paddingVertical: 11, gap: 3 },
  word: { fontWeight: "700" },
  actions: { flexDirection: "row" },
});
