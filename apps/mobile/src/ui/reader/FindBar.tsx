import { StyleSheet, Text, View } from "react-native";
import { useTheme } from "../ThemeContext";
import { layout, PaperAction, PaperField, typeRamp } from "../Paper";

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
    <View testID="reader-find-bar" style={[styles.bar, { backgroundColor: palette.paper, borderBottomColor: palette.line }]}>
      <View style={styles.search}>
        <PaperField
          testID="reader-find-input"
          accessibilityLabel="Find in book"
          autoFocus
          returnKeyType="search"
          placeholder="Find in book…"
          value={query}
          onChangeText={onChangeQuery}
          onSubmitEditing={onNext}
        />
      </View>
      <View style={styles.controls}>
        <View style={styles.countSlot}>
          {countLabel ? (
            <Text
              testID="reader-find-count" accessibilityLiveRegion="polite"
              style={[styles.count, { color: total === 0 ? palette.statusError : palette.inkSecondary }]}
            >
              {countLabel}
            </Text>
          ) : null}
        </View>
        <PaperAction testID="reader-find-prev" label="Previous match" iconOnly icon="up"
          disabled={total === 0} onPress={onPrev} />
        <PaperAction testID="reader-find-next" label="Next match" iconOnly icon="down"
          disabled={total === 0} onPress={onNext} />
        <PaperAction testID="reader-find-close" accessibilityLabel="Close find" label="Done" onPress={onClose} />
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  bar: {
    flexDirection: "row", flexWrap: "wrap", alignItems: "center", justifyContent: "flex-end", columnGap: 8,
    paddingHorizontal: layout.inset, paddingVertical: 8, borderBottomWidth: layout.hairline,
  },
  search: { flexGrow: 1, flexBasis: 144, minWidth: 128 },
  controls: { flexDirection: "row", alignItems: "center", flexWrap: "wrap", justifyContent: "flex-end" },
  countSlot: { minWidth: 36 },
  count: { ...typeRamp.meta, fontVariant: ["tabular-nums"], textAlign: "right" },
});
