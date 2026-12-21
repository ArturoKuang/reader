import { useTheme } from "../ThemeContext";
import { StyleSheet, Text, View } from "react-native";
import { layout, SectionLabel, typeRamp } from "../Paper";
import { themedStyles } from "../tokens";
import type { OpenConflict } from "../../sync/wire";

/**
 * Read-only. Reader on the Mac resolves the conflict; this phone does not.
 */
export function ConflictCard({ conflict }: { conflict: OpenConflict }) {
  const styles = sheets[useTheme().resolved];
  const kind = conflict.kind === "note" ? "note" : conflict.kind === "word" ? "word" : "highlight";
  return (
    <View
      accessibilityLabel={`conflict ${conflict.conflictId}`}
      testID={`conflict-card-${conflict.conflictId}`}
      style={styles.card}
    >
      <SectionLabel>Resolve on Mac</SectionLabel>
      <Text style={styles.heading}>
        This {kind} changed on {conflict.sides.length} devices
      </Text>
      <Text style={styles.body}>Both versions are kept. Pick one in Reader on your Mac.</Text>
    </View>
  );
}


const sheets = themedStyles((palette) => StyleSheet.create({
  card: {
    gap: 6, paddingVertical: layout.inset,
    borderTopWidth: layout.hairline, borderColor: palette.line,
  },
  heading: { ...typeRamp.title, color: palette.ink },
  body: { ...typeRamp.body, color: palette.inkSecondary },
}));
