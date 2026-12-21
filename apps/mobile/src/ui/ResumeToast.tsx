import { useTheme } from "./ThemeContext";
import { Pressable, StyleSheet, Text, View } from "react-native";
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
    borderWidth: 1,
    borderColor: palette.line,
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    gap: 8,
  },
  button: { minHeight: tokens.touchTarget, minWidth: tokens.touchTarget, justifyContent: "center", alignItems: "center" },
  lead: { flex: 1, fontSize: 13, color: palette.ink },
  action: { color: palette.accent, fontWeight: "600", fontSize: 13 },
  dismiss: { color: palette.inkSecondary, fontSize: 13 },
}));
