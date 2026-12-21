import { typeRamp } from "./Paper";
import { Icon } from "./Icon";
import { useTheme } from "./ThemeContext";
import { Pressable, StyleSheet, Text, View } from "react-native";
import { PACER_MAX_WPM, PACER_MIN_WPM, PACER_WPM_STEP, type PacerPreferences, type PacerRuntimeState } from "../reader/pacer";

export function PacerBar({
  prefs,
  runtime,
  bottomInset,
  onTogglePlay,
  onStepSentence,
  onChangeWpm,
  onToggleSpotlight,
  onToggleRamp,
  onClose,
}: {
  prefs: PacerPreferences;
  runtime: PacerRuntimeState;
  bottomInset: number;
  onTogglePlay: () => void;
  onStepSentence: (delta: -1 | 1) => void;
  onChangeWpm: (nextWpm: number) => void;
  onToggleSpotlight: () => void;
  onToggleRamp: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const effectiveWpm = runtime.effectiveWpm || prefs.wpm;
  const speedBadge = `${effectiveWpm} WPM${prefs.rampEnabled ? " ↗" : ""}`;
  const progressText =
    runtime.sentenceCount > 0 ? `${Math.min(runtime.sentenceIndex + 1, runtime.sentenceCount)} / ${runtime.sentenceCount}` : "Ready";

  return (
    <View testID="pacer-bar" style={[styles.container, {
      backgroundColor: palette.playerSurface, borderColor: palette.line, paddingBottom: Math.max(bottomInset, 8),
    }]}>
      <View style={styles.row}>
        <Text testID="pacer-progress-label" style={[styles.label, { color: palette.inkSecondary }]}>{progressText}</Text>
        {([
          ["spotlight", "Spotlight", "Toggle Focus Spotlight", prefs.spotlight, onToggleSpotlight],
          ["ramp", "Ramp", "Toggle Speed Ramp", prefs.rampEnabled, onToggleRamp],
        ] as const).map(([id, text, label, selected, press]) => (
          <Pressable key={id} testID={`pacer-${id}-toggle`} accessibilityRole="switch"
            accessibilityState={{ checked: selected }} accessibilityLabel={label} onPress={press} style={styles.button}>
            <Text style={[styles.toggle, { color: selected ? palette.accent : palette.inkSecondary,
              borderBottomColor: selected ? palette.rust : "transparent" }]}>{text}</Text>
          </Pressable>
        ))}
        <Pressable testID="pacer-close" accessibilityRole="button" accessibilityLabel="Close Silent Pacer"
          onPress={onClose} style={styles.button}>
          <Icon name="close" />
        </Pressable>
      </View>
      <View style={styles.row}>
        <View style={styles.group}>
          <Pressable testID="pacer-prev" accessibilityRole="button" accessibilityLabel="Previous sentence"
            onPress={() => onStepSentence(-1)} style={styles.button}><Icon name="back" /></Pressable>
          <Pressable testID="pacer-play-pause" accessibilityRole="button"
            accessibilityLabel={runtime.playing ? "Pause pacer" : "Play pacer"}
            onPress={onTogglePlay} style={[styles.play, { backgroundColor: palette.accent }]}>
            <Icon name={runtime.playing ? "pause" : "play"} filled color={palette.accentInk} />
          </Pressable>
          <Pressable testID="pacer-next" accessibilityRole="button" accessibilityLabel="Next sentence"
            onPress={() => onStepSentence(1)} style={styles.button}><Icon name="next" /></Pressable>
        </View>
        <View style={styles.group}>
          <Pressable testID="pacer-slower" accessibilityRole="button" accessibilityLabel="Decrease WPM"
            onPress={() => onChangeWpm(Math.max(PACER_MIN_WPM, prefs.wpm - PACER_WPM_STEP))}
            style={styles.button}><Icon name="minus" size={18} /></Pressable>
          <Text testID="pacer-speed-label" style={[styles.label, { color: palette.ink }]}>{speedBadge}</Text>
          <Pressable testID="pacer-faster" accessibilityRole="button" accessibilityLabel="Increase WPM"
            onPress={() => onChangeWpm(Math.min(PACER_MAX_WPM, prefs.wpm + PACER_WPM_STEP))}
            style={styles.button}><Icon name="add" size={18} /></Pressable>
        </View>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  container: { paddingHorizontal: 8, borderTopWidth: StyleSheet.hairlineWidth, gap: 6 },
  row: { flexDirection: "row", alignItems: "center", justifyContent: "space-around", flexWrap: "wrap" },
  group: { flexDirection: "row", alignItems: "center" },
  button: { minHeight: 48, minWidth: 48, alignItems: "center", justifyContent: "center" },
  play: { height: 52, width: 52, borderRadius: 26, alignItems: "center", justifyContent: "center" },
  label: { ...typeRamp.folio, fontVariant: ["tabular-nums"] },
  toggle: { ...typeRamp.label, paddingHorizontal: 6, paddingVertical: 7, borderBottomWidth: 2 },
});
