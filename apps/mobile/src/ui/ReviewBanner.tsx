import { Pressable, StyleSheet, Text } from "react-native";
import { Icon } from "./Icon";
import { layout, typeRamp } from "./Paper";
import { useTheme } from "./ThemeContext";

export function ReviewBanner({ dueCount, onPress }: {
  dueCount: number | null;
  onPress: () => void;
}) {
  const { palette } = useTheme();
  if (dueCount === 0) return null;
  return (
    <Pressable
      testID="library-review-banner"
      onPress={onPress}
      accessibilityRole="button"
      accessibilityLabel={dueCount === null ? "Review" : `Review ${dueCount} due`}
      style={({ pressed }) => [
        styles.row,
        { backgroundColor: pressed ? palette.pill : palette.paper, borderColor: palette.line },
      ]}
    >
      <Text style={[styles.title, { color: palette.ink }]}>{dueCount === null ? "Review" : `Review · ${dueCount} due`}</Text>
      <Icon name="arrow" color={palette.muted} size={18} />
    </Pressable>
  );
}

const styles = StyleSheet.create({
  row: {
    flexDirection: "row",
    alignItems: "center",
    minHeight: layout.target,
    gap: 8,
    paddingVertical: 10,
    marginBottom: 12,
    borderBottomWidth: layout.hairline,
  },
  title: { ...typeRamp.folio, flex: 1, fontWeight: "600" },
});
