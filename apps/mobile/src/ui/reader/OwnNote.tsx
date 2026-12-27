import { Pressable, StyleSheet, Text, View } from "react-native";
import { ownWords } from "../../shared/cardPalette";
import type { EarlierNote } from "../../shared/relatedNotes";
import { Icon } from "../Icon";
import { layout, typeRamp } from "../Paper";
import { useTheme } from "../ThemeContext";

/** The reader's own words as a card. A note is yellow. A kept word is white with a yellow outline. */
export function OwnNote({ note, detail, lines, selected, onPress, testID }: {
  note: EarlierNote;
  /** A quieter line under the words. */
  detail?: string;
  /** How much of a long note to show. All of it when absent. */
  lines?: number;
  selected?: boolean;
  onPress?: () => void;
  testID?: string;
}) {
  const { palette, resolved } = useTheme();
  const colors = ownWords(resolved === "dark");
  const [ink, muted] = note.word ? [palette.ink, palette.muted] : [colors.ink, colors.muted];
  const said = (
    <>
      <View style={styles.words}>
        {note.question ? <Text style={[typeRamp.meta, { color: muted }]} numberOfLines={lines}>{note.question}</Text> : null}
        <Text selectable={!onPress} style={[typeRamp.body, { color: ink }]} numberOfLines={lines}>
          {note.word ? <Text style={styles.word}>{note.word}: </Text> : null}{note.body}
        </Text>
        {detail ? <Text style={[typeRamp.meta, { color: muted }]} numberOfLines={2}>{detail}</Text> : null}
      </View>
      {selected ? <Icon name="check" size={18} color={ink} /> : null}
    </>
  );
  const look = [styles.card, note.word ? { borderColor: colors.line, borderWidth: 1.5 } : { backgroundColor: colors.fill }];
  if (!onPress) return <View testID={testID} style={look}>{said}</View>;
  return (
    <Pressable testID={testID} accessibilityRole="button" accessibilityState={selected === undefined ? undefined : { selected }}
      onPress={onPress} style={({ pressed }) => [look, pressed && styles.pressed]}>
      {said}
    </Pressable>
  );
}

const styles = StyleSheet.create({
  card: { flexDirection: "row", alignItems: "center", gap: 10, minHeight: layout.target, borderRadius: layout.radius, paddingHorizontal: 14, paddingVertical: 11 },
  words: { flex: 1, gap: 3 },
  word: { fontWeight: "700" },
  pressed: { opacity: 0.75 },
});
