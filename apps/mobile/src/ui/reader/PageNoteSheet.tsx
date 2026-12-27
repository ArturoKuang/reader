import { useState } from "react";
import { StyleSheet, Text, TextInput, View } from "react-native";
import { ownWords } from "../../shared/cardPalette";
import { layout, PaperAction, typeRamp } from "../Paper";
import { PaperSheet } from "../PaperSheet";
import { useTheme } from "../ThemeContext";

/** A note about the whole page. Closing the sheet keeps whatever has been written. */
export function PageNoteSheet({ locationLabel, onSave, onClose }: {
  locationLabel: string;
  onSave: (body: string) => void;
  onClose: () => void;
}) {
  const { palette, resolved } = useTheme();
  const colors = ownWords(resolved === "dark");
  const [body, setBody] = useState("");
  const text = body.trim();

  function close() {
    if (text) onSave(text);
    onClose();
  }

  return (
    <PaperSheet name="page-note" title="Page note" visible onClose={close}>
      <Text style={[typeRamp.meta, { color: palette.muted }]}>{locationLabel}</Text>
      <TextInput
        testID="page-note-input"
        accessibilityLabel="Write a page note"
        autoFocus
        multiline
        placeholder="Write a note for this page"
        placeholderTextColor={colors.muted}
        selectionColor={colors.line}
        value={body}
        onChangeText={setBody}
        style={[styles.editor, { color: colors.ink, backgroundColor: colors.fill }]}
      />
      <View style={styles.actions}>
        <PaperAction testID="page-note-save" label="Keep" accessibilityLabel="Keep page note" disabled={!text} onPress={close} />
      </View>
    </PaperSheet>
  );
}

const styles = StyleSheet.create({
  editor: { ...typeRamp.body, minHeight: 110, maxHeight: 240, padding: 14, borderRadius: layout.radius, textAlignVertical: "top" },
  actions: { flexDirection: "row" },
});
