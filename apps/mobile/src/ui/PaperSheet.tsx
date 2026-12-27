import { useSyncExternalStore, type ReactNode } from "react";
import { Keyboard, KeyboardAvoidingView, Modal, Platform, Pressable, ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { layout, PaperAction, typeRamp } from "./Paper";
import { useTheme } from "./ThemeContext";

function watchKeyboard(refresh: () => void) {
  const show = Keyboard.addListener("keyboardDidShow", refresh);
  const hide = Keyboard.addListener("keyboardDidHide", refresh);
  return () => { show.remove(); hide.remove(); };
}

function KeyboardDismissal() {
  const visible = useSyncExternalStore(watchKeyboard, () => Keyboard.isVisible(), () => false);
  return visible ? <PaperAction label="Dismiss handle" icon="down" iconOnly onPress={() => Keyboard.dismiss()} /> : null;
}

// Sheets stay above the keyboard and scroll independently of what is behind them.
export function PaperSheet({ name, title, visible, busy = false, onClose, children }: {
  name: "sync" | "update" | "page-note" | "note-peek" | "connect";
  title: string;
  visible: boolean;
  busy?: boolean;
  onClose: () => void;
  children: ReactNode;
}) {
  const { palette, reducedMotion } = useTheme();
  const insets = useSafeAreaInsets();
  return (
    <Modal transparent animationType={reducedMotion ? "none" : "slide"} visible={visible}
      onRequestClose={busy ? undefined : onClose}>
      <KeyboardAvoidingView accessibilityViewIsModal style={[styles.root, { paddingTop: insets.top }]}
        behavior={Platform.OS === "ios" ? "padding" : undefined}>
        <Pressable
          accessibilityRole="button" accessibilityLabel={`Dismiss ${name} sheet`} testID={`${name}-sheet-backdrop`}
          disabled={busy} onPress={onClose} style={[StyleSheet.absoluteFill, { backgroundColor: palette.backdrop }]}
        />
        <View testID={`${name}-sheet`} accessibilityLabel={`${name} sheet`}
          style={[styles.sheet, { backgroundColor: palette.paper }]}>
          <View style={[styles.header, { borderColor: palette.line }]}>
            <Text accessibilityRole="header" accessibilityLiveRegion="polite"
              testID={`${name}-sheet-headline`} style={[styles.heading, { color: palette.ink }]}>{title}</Text>
            {name === "sync" && visible ? <KeyboardDismissal /> : null}
            <PaperAction label={`Close ${name} sheet`} icon="close" iconOnly disabled={busy} onPress={onClose}
              testID={`${name}-sheet-close`} />
          </View>
          <ScrollView keyboardShouldPersistTaps="handled" keyboardDismissMode="on-drag"
            contentContainerStyle={[styles.content, { paddingBottom: insets.bottom + layout.inset }]}>
            {children}
          </ScrollView>
        </View>
      </KeyboardAvoidingView>
    </Modal>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, justifyContent: "flex-end", alignItems: "center" },
  sheet: {
    maxHeight: "92%", width: "100%", maxWidth: layout.maxWidth,
    borderTopLeftRadius: layout.inset, borderTopRightRadius: layout.inset, overflow: "hidden",
  },
  header: {
    flexDirection: "row", minHeight: 62, paddingLeft: layout.gutter, paddingRight: 10,
    paddingVertical: 8, alignItems: "center", gap: 8, borderBottomWidth: layout.hairline,
  },
  heading: { ...typeRamp.heading, flex: 1 },
  content: { paddingHorizontal: layout.gutter, paddingTop: layout.inset, gap: layout.gap },
});
