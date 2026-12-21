import { useState } from "react";
import { Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import { cardPalette, tokens } from "../tokens";

export function PageNoteSheet({
  locationLabel,
  paper,
  onSave,
  onClose,
}: {
  locationLabel: string;
  paper: string;
  onSave: (body: string) => void;
  onClose: () => void;
}) {
  const colors = cardPalette(paper);
  const [body, setBody] = useState("");

  function submit() {
    const trimmed = body.trim();
    if (!trimmed) return;
    onSave(trimmed);
    setBody("");
    onClose();
  }

  return (
    <View testID="page-note-sheet" style={styles.sheet}>
      <Text style={[styles.heading, { color: colors.noteInk }]}>Page note</Text>
      <Text style={[styles.caption, { color: colors.muted }]}>{locationLabel}</Text>
      <TextInput
        testID="page-note-input"
        accessibilityLabel="Write a page note"
        autoFocus
        multiline
        placeholder="Write a note for this page…"
        placeholderTextColor={colors.muted}
        value={body}
        onChangeText={setBody}
        style={[styles.input, { backgroundColor: paper, color: colors.noteInk, borderColor: colors.noteEdge }]}
      />
      <View style={styles.actions}>
        <Pressable
          testID="page-note-save"
          accessibilityRole="button"
          disabled={!body.trim()}
          onPress={submit}
          style={[styles.primary, { backgroundColor: body.trim() ? colors.noteInk : colors.note, borderColor: colors.noteEdge, borderWidth: 1 }]}
        >
          <Text style={[styles.primaryLabel, { color: body.trim() ? colors.note : colors.muted }]}>Save page note</Text>
        </Pressable>
        <Pressable
          testID="page-note-cancel"
          accessibilityRole="button"
          onPress={onClose}
          style={[styles.secondary, { backgroundColor: paper }]}
        >
          <Text style={[styles.secondaryLabel, { color: colors.noteInk }]}>Cancel</Text>
        </Pressable>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  sheet: { paddingTop: 12, gap: 10 },
  heading: { fontSize: tokens.type.heading.size, fontWeight: tokens.type.heading.weight },
  caption: { fontSize: 13 },
  input: {
    minHeight: 96,
    maxHeight: 180,
    borderRadius: 10,
    borderWidth: 1,
    paddingHorizontal: 12,
    paddingVertical: 10,
    fontSize: 16,
    textAlignVertical: "top",
  },
  actions: { flexDirection: "row", gap: 10 },
  primary: { flex: 1, minHeight: tokens.touchTarget, borderRadius: 10, alignItems: "center", justifyContent: "center" },
  primaryLabel: { fontSize: 15, fontWeight: "600" },
  secondary: { minHeight: tokens.touchTarget, borderRadius: 10, paddingHorizontal: 16, alignItems: "center", justifyContent: "center" },
  secondaryLabel: { fontSize: 15, fontWeight: "500" },
});
