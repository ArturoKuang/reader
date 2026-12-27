import { Pressable, StyleSheet, Text, View, useWindowDimensions } from "react-native";
import type { ReadingThemeOption } from "../shared/settings";
import { Icon } from "./Icon";
import { layout, typeRamp } from "./Paper";
import { pageTheme } from "../shared/readingThemes";
import { useAppDark, useTheme } from "./ThemeContext";
import { readingThemes } from "./tokens";

const themes: ReadingThemeOption[] = ["original", "paper", "quiet", "night"];

export function ThemeChoices({ value, onChange, testPrefix }: {
  value: ReadingThemeOption;
  onChange: (next: ReadingThemeOption) => void;
  testPrefix: "appearance-theme" | "settings-reading-theme";
}) {
  const { palette } = useTheme();
  const dark = useAppDark();
  const { width, fontScale } = useWindowDimensions();
  const twoColumns = width / fontScale < 350 || fontScale > 1.25;
  return (
    <View style={styles.choices}>
      {themes.map((id) => {
        const { label } = readingThemes[id];
        const spec = pageTheme(id, dark);
        const active = id === value;
        return (
          <Pressable
            key={id}
            testID={`${testPrefix}-${id}`}
            accessibilityRole="button"
            accessibilityLabel={testPrefix === "appearance-theme" ? `${label} theme` : label}
            accessibilityState={{ selected: active }}
            onPress={() => onChange(id)}
            style={({ pressed }) => [
              styles.swatch, twoColumns && styles.wideSwatch, pressed && { backgroundColor: palette.subtle },
            ]}
          >
            <View style={[
              styles.sample,
              { backgroundColor: spec.background, borderColor: active ? palette.accent : palette.muted },
              active && styles.selectedSample,
            ]}>
              <Text accessible={false} style={[typeRamp.title, { color: spec.ink }]}>Aa</Text>
              {active ? <View style={[styles.check, { backgroundColor: palette.accent }]}>
                <Icon name="check" color={palette.accentInk} size={14} />
              </View> : null}
            </View>
            <Text style={[styles.optionText, { color: active ? palette.accent : palette.inkSecondary }]}>{label}</Text>
          </Pressable>
        );
      })}
    </View>
  );
}

// The same choices work in both the reader and the app's defaults.
export function ChoiceRow<T extends string | number>({ options, value, testPrefix, onChange }: {
  options: readonly { id: T; label: string }[];
  value: T;
  testPrefix: string;
  onChange: (next: T) => void;
}) {
  const { palette } = useTheme();
  const { width, fontScale } = useWindowDimensions();
  const threeColumns = options.length === 6 && width / fontScale < 370;
  return (
    <View style={styles.choices}>
      {options.map(({ id, label }) => {
        const active = value === id;
        return (
          <Pressable key={id} testID={`${testPrefix}-${id}`}
            accessibilityRole="button" accessibilityState={{ selected: active }}
            onPress={() => onChange(id)}
            style={({ pressed }) => [
              styles.option, threeColumns && styles.wideOption, { backgroundColor: active ? palette.pill : palette.subtle },
              pressed && styles.pressed,
            ]}
          >
            <Text style={[styles.optionText, { color: active ? palette.ink : palette.muted }]}>{label}</Text>
          </Pressable>
        );
      })}
    </View>
  );
}

const styles = StyleSheet.create({
  choices: { flexDirection: "row", flexWrap: "wrap", columnGap: 6, rowGap: 6 },
  swatch: { flexGrow: 1, flexBasis: "22%", minWidth: 54, alignItems: "center", paddingVertical: 4, gap: 7 },
  wideSwatch: { flexBasis: "46%" },
  sample: {
    width: "85%", maxWidth: 94, minHeight: 48, borderRadius: 7,
    borderWidth: layout.hairline, justifyContent: "center", alignItems: "center",
  },
  selectedSample: { borderWidth: 2 },
  check: {
    position: "absolute", bottom: -5, right: -5, height: 18, width: 18,
    alignItems: "center", justifyContent: "center", borderRadius: 9,
  },
  option: {
    flexGrow: 1, maxWidth: "100%", minWidth: layout.target, minHeight: layout.target, paddingHorizontal: 9,
    alignItems: "center", justifyContent: "center", borderRadius: 11,
  },
  pressed: { opacity: 0.6 },
  wideOption: { flexBasis: "30%" },
  optionText: { ...typeRamp.label, textAlign: "center", fontVariant: ["tabular-nums"] },
});
