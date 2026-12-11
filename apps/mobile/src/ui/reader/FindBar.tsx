import { Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import { useTheme } from "../ThemeProvider";
import { tokens } from "../tokens";

export interface FindState {
  open: boolean;
  query: string;
  total: number;
  active: number;
}

export function FindBar({
  query,
  total,
  active,
  onChangeQuery,
  onPrev,
  onNext,
  onClose,
}: {
  query: string;
  total: number;
  active: number;
  onChangeQuery: (value: string) => void;
  onPrev: () => void;
  onNext: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const hasQuery = query.trim().length > 0;
  const countLabel = !hasQuery ? "" : total === 0 ? "0 / 0" : `${active} / ${total}`;

  return (
    <View
      testID="reader-find-bar"
      style={[styles.bar, { backgroundColor: palette.paper, borderBottomColor: palette.line }]}
    >
      <TextInput
        testID="reader-find-input"
        accessibilityLabel="Find in book"
        autoFocus
        autoCorrect={false}
        autoCapitalize="none"
        returnKeyType="search"
        placeholder="Find in book…"
        placeholderTextColor={palette.muted}
        value={query}
        onChangeText={onChangeQuery}
        onSubmitEditing={onNext}
        style={[styles.input, { backgroundColor: palette.subtle, color: palette.ink }]}
      />
      {countLabel ? (
        <Text
          testID="reader-find-count"
          style={[styles.count, { color: total === 0 ? palette.statusError : palette.inkSecondary }]}
        >
          {countLabel}
        </Text>
      ) : null}
      <Pressable
        testID="reader-find-prev"
        accessibilityRole="button"
        accessibilityLabel="Previous match"
        disabled={total === 0}
        onPress={onPrev}
        style={[styles.stepBtn, total === 0 && styles.disabled]}
      >
        <Text style={[styles.stepLabel, { color: palette.ink }]}>↑</Text>
      </Pressable>
      <Pressable
        testID="reader-find-next"
        accessibilityRole="button"
        accessibilityLabel="Next match"
        disabled={total === 0}
        onPress={onNext}
        style={[styles.stepBtn, total === 0 && styles.disabled]}
      >
        <Text style={[styles.stepLabel, { color: palette.ink }]}>↓</Text>
      </Pressable>
      <Pressable
        testID="reader-find-close"
        accessibilityRole="button"
        accessibilityLabel="Close find"
        onPress={onClose}
        style={styles.doneBtn}
      >
        <Text style={[styles.doneLabel, { color: palette.accent }]}>Done</Text>
      </Pressable>
    </View>
  );
}

const styles = StyleSheet.create({
  bar: {
    flexDirection: "row",
    alignItems: "center",
    gap: 6,
    paddingHorizontal: 12,
    paddingVertical: 8,
    borderBottomWidth: 1,
  },
  input: {
    flex: 1,
    minHeight: 40,
    borderRadius: 10,
    paddingHorizontal: 12,
    fontSize: 16,
  },
  count: {
    fontSize: 13,
    fontWeight: "600",
    fontVariant: ["tabular-nums"],
    minWidth: 40,
    textAlign: "right",
  },
  stepBtn: {
    minWidth: tokens.touchTarget,
    minHeight: tokens.touchTarget,
    alignItems: "center",
    justifyContent: "center",
  },
  stepLabel: {
    fontSize: 18,
    fontWeight: "600",
  },
  doneBtn: {
    minHeight: tokens.touchTarget,
    justifyContent: "center",
    paddingHorizontal: 6,
  },
  doneLabel: {
    fontSize: 15,
    fontWeight: "600",
  },
  disabled: {
    opacity: 0.35,
  },
});
