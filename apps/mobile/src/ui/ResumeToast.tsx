import { useTheme } from "./ThemeContext";
import { Pressable, StyleSheet, Text, View } from "react-native";
import { layout, typeRamp } from "./Paper";
import { themedStyles, tokens } from "./tokens";
import type { PositionToastView } from "./resumeOffer";

export function PositionToast({
  toast,
  onAction,
  onDismiss,
}: {
  toast: PositionToastView;
  onAction: () => void;
  onDismiss: () => void;
}) {
  const styles = sheets[useTheme().resolved];
  return (
    <View testID="position-toast" accessibilityLabel="position toast" style={styles.toast}>
      <Text style={styles.lead}>{toast.lead}</Text>
      <Pressable style={styles.button} accessibilityRole="button" accessibilityLabel={toast.action} onPress={onAction}>
        <Text style={styles.action}>{toast.action}</Text>
      </Pressable>
      <Pressable style={styles.button} accessibilityRole="button" accessibilityLabel="Dismiss position toast" onPress={onDismiss}>
        <Text style={styles.dismiss}>OK</Text>
      </Pressable>
    </View>
  );
}

const sheets = themedStyles((palette) => StyleSheet.create({
  toast: {
    position: "absolute",
    left: 14,
    right: 14,
    bottom: 60,
    paddingVertical: 2,
    paddingHorizontal: 12,
    borderRadius: tokens.radius.card,
    backgroundColor: palette.paper,
    borderWidth: layout.hairline,
    borderColor: palette.line,
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    gap: 8,
  },
  button: { minHeight: tokens.touchTarget, minWidth: tokens.touchTarget, justifyContent: "center", alignItems: "center" },
  lead: { ...typeRamp.folio, flex: 1, color: palette.ink },
  action: { ...typeRamp.label, color: palette.accent },
  dismiss: { color: palette.inkSecondary, fontSize: 13 },
}));
