import { Pressable, StyleSheet, Text, View } from "react-native";
import { useTheme } from "./ThemeProvider";
import { tokens } from "./tokens";

export function ReviewBanner({
  dueCount,
  onPress,
}: {
  dueCount: number;
  onPress: () => void;
}) {
  const { palette } = useTheme();
  if (dueCount <= 0) return null;
  return (
    <Pressable
      testID="library-review-banner"
      onPress={onPress}
      style={[
        styles.banner,
        { backgroundColor: palette.paper, borderColor: palette.line },
      ]}
      accessibilityRole="button"
      accessibilityLabel={`Review ${dueCount} due`}
    >
      <View style={styles.copy}>
        <Text style={[styles.title, { color: palette.ink }]}>Review · {dueCount} due</Text>
        <Text style={[styles.subtitle, { color: palette.muted }]}>Focused FSRS-6 recall session</Text>
      </View>
      <Text style={[styles.arrow, { color: palette.muted }]}>→</Text>
    </Pressable>
  );
}

const styles = StyleSheet.create({
  banner: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    marginHorizontal: 14,
    marginTop: 10,
    paddingHorizontal: 14,
    paddingVertical: 12,
    borderRadius: tokens.radius.card,
    borderWidth: 1,
  },
  copy: { flex: 1, gap: 2 },
  title: { fontSize: 15, fontWeight: "600" },
  subtitle: { fontSize: 13 },
  arrow: { fontSize: 18, marginLeft: 8 },
});
