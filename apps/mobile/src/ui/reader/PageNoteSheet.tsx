import { useState } from "react";
import { Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import { layout, PaperAction, typeRamp } from "../Paper";
import { cardPalette } from "../tokens";
import { NoteTitle } from "./HighlightCard";

export function PageNoteSheet({
  locationLabel, paper, onSave, onClose,
}: {
  locationLabel: string;
  paper: string;
  onSave: (body: string) => void;
  onClose: () => void;
}) {
  const colors = cardPalette(paper);
  const [body, setBody] = useState("");
  const text = body.trim();

  function submit() {
    if (!text) return;
    onSave(text);
    onClose();
  }

  return (
    <View testID="page-note-sheet">
      <View style={styles.header}>
        <NoteTitle label="Page note" location={locationLabel} color={colors.noteInk} />
        <Pressable testID="page-note-save" accessibilityLabel="Save page note" accessibilityRole="button"
          disabled={!text} accessibilityState={{ disabled: !text }} onPress={submit} style={styles.save}>
          <Text style={[typeRamp.label, { color: text ? colors.noteInk : colors.muted }]}>Save</Text>
        </Pressable>
        <PaperAction testID="page-note-cancel" label="Cancel page note" icon="close" iconOnly
          color={colors.noteInk} onPress={onClose} />
      </View>
      <TextInput
        testID="page-note-input"
        accessibilityLabel="Write a page note"
        autoFocus
        multiline
        placeholder="Write a note for this page…"
        placeholderTextColor={colors.muted}
        selectionColor={colors.noteInk}
        value={body}
        onChangeText={setBody}
        style={[styles.editor, { color: colors.noteInk, borderBottomColor: colors.noteEdge }]}
      />
    </View>
  );
}

const styles = StyleSheet.create({
  header: { flexDirection: "row", alignItems: "center", marginRight: -10 },
  save: { minHeight: layout.target, minWidth: layout.target, alignItems: "center", justifyContent: "center" },
  editor: {
    ...typeRamp.note, minHeight: 86, maxHeight: 190, padding: 0,
    paddingBottom: 8, borderBottomWidth: layout.hairline, textAlignVertical: "top",
  },
});
