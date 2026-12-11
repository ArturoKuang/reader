import { useState } from "react";
import { KeyboardAvoidingView, Platform, Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { useTheme } from "../ThemeProvider";
import { tokens } from "../tokens";

export function PageNoteSheet({
  locationLabel,
  onSave,
  onClose,
}: {
  locationLabel: string;
  onSave: (body: string) => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const [body, setBody] = useState("");

  function submit() {
    const trimmed = body.trim();
    if (!trimmed) return;
    onSave(trimmed);
    setBody("");
    onClose();
  }

  return (
    <KeyboardAvoidingView
      style={styles.overlay}
      behavior={Platform.OS === "ios" ? "padding" : undefined}
      pointerEvents="box-none"
    >
      <Pressable
        testID="page-note-backdrop"
        accessibilityLabel="Dismiss page note"
        onPress={onClose}
        style={[styles.backdrop, { backgroundColor: palette.backdrop }]}
      />
      <View
        testID="page-note-sheet"
        style={[
          styles.sheet,
          { backgroundColor: palette.paper, borderTopColor: palette.line, paddingBottom: Math.max(insets.bottom, 16) },
        ]}
      >
        <View style={[styles.handle, { backgroundColor: palette.line }]} />
        <Text style={[styles.heading, { color: palette.ink }]}>Page note</Text>
        <Text style={[styles.caption, { color: palette.inkSecondary }]}>{locationLabel}</Text>
        <TextInput
          testID="page-note-input"
          accessibilityLabel="Write a page note"
          autoFocus
          multiline
          placeholder="Write a note for this page…"
          placeholderTextColor={palette.muted}
          value={body}
          onChangeText={setBody}
          style={[styles.input, { backgroundColor: palette.subtle, color: palette.ink, borderColor: palette.line }]}
        />
        <View style={styles.actions}>
          <Pressable
            testID="page-note-save"
            accessibilityRole="button"
            disabled={!body.trim()}
            onPress={submit}
            style={[styles.primary, { backgroundColor: palette.accent, opacity: body.trim() ? 1 : 0.45 }]}
          >
            <Text style={[styles.primaryLabel, { color: palette.accentInk }]}>Save page note</Text>
          </Pressable>
          <Pressable
            testID="page-note-cancel"
            accessibilityRole="button"
            onPress={onClose}
            style={[styles.secondary, { backgroundColor: palette.subtle }]}
          >
            <Text style={[styles.secondaryLabel, { color: palette.ink }]}>Cancel</Text>
          </Pressable>
        </View>
      </View>
    </KeyboardAvoidingView>
  );
}

const styles = StyleSheet.create({
  overlay: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0, justifyContent: "flex-end", zIndex: 25 },
  backdrop: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0 },
  sheet: {
    borderTopLeftRadius: tokens.radius.sheet,
    borderTopRightRadius: tokens.radius.sheet,
    borderTopWidth: 1,
    paddingHorizontal: 16,
    paddingTop: 10,
    gap: 10,
  },
  handle: { width: 36, height: 4, borderRadius: 2, alignSelf: "center", marginBottom: 4 },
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
