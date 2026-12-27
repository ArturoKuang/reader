import { Pressable, StyleSheet, Text, View } from "react-native";
import { homeKind } from "./homeLayout";
import { typeRamp } from "./Paper";
import { useTheme } from "./ThemeContext";

/** A few ways to see the same thing. Android has chips for it. */
export function Segments<T extends string>({ options, value, testPrefix, onChange }: {
  options: readonly { id: T; label: string }[];
  value: T;
  testPrefix: string;
  onChange: (value: T) => void;
}) {
  const { palette, isDark } = useTheme();
  const android = homeKind === "android";
  return (
    <View accessibilityRole="tablist" style={[styles.segments, android ? styles.chips : { backgroundColor: palette.subtle }]}>
      {options.map(({ id, label }) => {
        const on = value === id;
        return (
          <Pressable key={id} testID={`${testPrefix}-${id}`} accessibilityRole="tab" accessibilityState={{ selected: on }} hitSlop={4}
            onPress={() => onChange(id)}
            style={[styles.segment, android
              ? [styles.chip, on ? { backgroundColor: palette.pill, borderColor: palette.pill } : { borderColor: palette.line }]
              : on && [styles.raised, { backgroundColor: isDark ? palette.pill : palette.paper }]]}>
            <Text style={[typeRamp.label, { color: on ? palette.ink : palette.muted, fontWeight: on ? "600" : "500" }]}>{label}</Text>
          </Pressable>
        );
      })}
    </View>
  );
}

const styles = StyleSheet.create({
  segments: { alignSelf: "flex-start", flexDirection: "row", borderRadius: 99, padding: 3 },
  segment: { paddingHorizontal: 16, minHeight: 38, justifyContent: "center", borderRadius: 99 },
  raised: { elevation: 1, shadowColor: "#000000", shadowOpacity: 0.12, shadowRadius: 3, shadowOffset: { width: 0, height: 1 } },
  chips: { gap: 8, padding: 0 },
  chip: { borderRadius: 8, borderWidth: 1 },
});
