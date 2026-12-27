import { useEffect, useState } from "react";
import { StyleSheet, Text, View } from "react-native";
import { connectedTo, sameNote } from "../../shared/noteText";
import { placeOf, type EarlierNote } from "../../shared/relatedNotes";
import { PaperAction, typeRamp } from "../Paper";
import { PaperSheet } from "../PaperSheet";
import { useTheme } from "../ThemeContext";
import { OwnNote } from "./OwnNote";

/**
 * An earlier note with the passage it came from, before deciding to go there. The notes it is
 * connected to open in the same place.
 */
export function NotePeek({ note: first, book, everyNote, onOpen, onClose }: {
  note: EarlierNote;
  /** The open book's fingerprint. */
  book: string;
  everyNote: () => Promise<EarlierNote[]>;
  onOpen: (note: EarlierNote) => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const [trail, setTrail] = useState([first]);
  const [notes, setNotes] = useState<EarlierNote[]>([]);
  useEffect(() => {
    let live = true;
    void everyNote().then((found) => live && setNotes(found)).catch(() => {});
    return () => { live = false; };
  }, [everyNote]);

  const note = trail[trail.length - 1]!;
  const connected = connectedTo(notes.find((item) => sameNote(item, note)) ?? note, notes);
  const here = note.book === book;
  return (
    <PaperSheet name="note-peek" title={note.word ? "Your word" : "Your note"} visible onClose={onClose}>
      <OwnNote note={note} />
      {note.quote ? <Text style={[typeRamp.passage, { color: palette.ink }]}>{note.quote}</Text> : null}
      <Text style={[typeRamp.meta, { color: palette.muted }]}>
        {here ? placeOf(note, book) : [note.bookTitle, note.page ? `page ${note.page}` : note.section].filter(Boolean).join(", ")}
      </Text>
      {connected.length ? (
        <View style={styles.connected}>
          <Text style={[typeRamp.meta, { color: palette.muted }]}>Connected</Text>
          {connected.map((other) => (
            <OwnNote key={other.book + other.id} testID="note-peek-connected" note={other} detail={placeOf(other, book)} lines={3}
              onPress={() => setTrail([...trail, other])} />
          ))}
        </View>
      ) : null}
      <View style={styles.actions}>
        <PaperAction testID="note-peek-open" label={here ? "Go to this line" : "Open the book here"} icon="arrow" onPress={() => onOpen(note)} />
        {trail.length > 1 ? <PaperAction testID="note-peek-back" label="Back" icon="back" onPress={() => setTrail(trail.slice(0, -1))} /> : null}
      </View>
    </PaperSheet>
  );
}

const styles = StyleSheet.create({
  connected: { gap: 8 },
  actions: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
});
