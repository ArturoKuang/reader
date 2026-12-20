import { Pressable, StyleSheet, Text, View } from "react-native";
import { PACER_MAX_WPM, PACER_MIN_WPM, PACER_WPM_STEP, type PacerPreferences, type PacerRuntimeState } from "../reader/pacer";
import { tokens } from "./tokens";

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
  const effectiveWpm = runtime.effectiveWpm || prefs.wpm;
  const speedBadge = `${effectiveWpm} WPM${prefs.rampEnabled ? " ↗" : ""}`;
  const progressText =
    runtime.sentenceCount > 0 ? `${Math.min(runtime.sentenceIndex + 1, runtime.sentenceCount)} / ${runtime.sentenceCount}` : "Ready";

  return (
    <View testID="pacer-bar" style={[styles.container, { bottom: Math.max(bottomInset, 8) + 28 }]}>
      <View style={styles.topRow}>
        <Text testID="pacer-speed-label" style={styles.speedLabel}>
          {speedBadge}
        </Text>
        <Text testID="pacer-progress-label" style={styles.progressLabel}>
          {progressText}
        </Text>
        <Pressable
          testID="pacer-close"
          accessibilityRole="button"
          accessibilityLabel="Close Silent Pacer"
          onPress={onClose}
          style={styles.iconButton}
        >
          <Text style={styles.iconLabel}>✕</Text>
        </Pressable>
      </View>

      <View style={styles.controlsRow}>
        <View style={styles.transportGroup}>
          <Pressable
            testID="pacer-prev"
            accessibilityRole="button"
            accessibilityLabel="Previous sentence"
            onPress={() => onStepSentence(-1)}
            style={styles.iconButton}
          >
            <Text style={styles.iconLabel}>‹</Text>
          </Pressable>
          <Pressable
            testID="pacer-play-pause"
            accessibilityRole="button"
            accessibilityLabel={runtime.playing ? "Pause pacer" : "Play pacer"}
            onPress={onTogglePlay}
            style={styles.playButton}
          >
            <Text style={styles.playLabel}>{runtime.playing ? "⏸" : "▶"}</Text>
          </Pressable>
          <Pressable
            testID="pacer-next"
            accessibilityRole="button"
            accessibilityLabel="Next sentence"
            onPress={() => onStepSentence(1)}
            style={styles.iconButton}
          >
            <Text style={styles.iconLabel}>›</Text>
          </Pressable>
        </View>

        <View style={styles.stepperGroup}>
          <Pressable
            testID="pacer-slower"
            accessibilityRole="button"
            accessibilityLabel="Decrease WPM"
            onPress={() => onChangeWpm(Math.max(PACER_MIN_WPM, prefs.wpm - PACER_WPM_STEP))}
            style={styles.pillButton}
          >
            <Text style={styles.pillText}>−</Text>
          </Pressable>
          <Pressable
            testID="pacer-faster"
            accessibilityRole="button"
            accessibilityLabel="Increase WPM"
            onPress={() => onChangeWpm(Math.min(PACER_MAX_WPM, prefs.wpm + PACER_WPM_STEP))}
            style={styles.pillButton}
          >
            <Text style={styles.pillText}>+</Text>
          </Pressable>
        </View>

        <View style={styles.togglesGroup}>
          <Pressable
            testID="pacer-spotlight-toggle"
            accessibilityRole="button"
            accessibilityLabel="Toggle Focus Spotlight"
            onPress={onToggleSpotlight}
            style={[styles.togglePill, prefs.spotlight ? styles.togglePillOn : null]}
          >
            <Text style={[styles.toggleText, prefs.spotlight ? styles.toggleTextOn : null]}>Spotlight</Text>
          </Pressable>
          <Pressable
            testID="pacer-ramp-toggle"
            accessibilityRole="button"
            accessibilityLabel="Toggle Speed Ramp"
            onPress={onToggleRamp}
            style={[styles.togglePill, prefs.rampEnabled ? styles.togglePillOn : null]}
          >
            <Text style={[styles.toggleText, prefs.rampEnabled ? styles.toggleTextOn : null]}>Ramp</Text>
          </Pressable>
        </View>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  container: {
    position: "absolute",
    left: 12,
    right: 12,
    backgroundColor: tokens.paper,
    borderRadius: 16,
    borderWidth: 1,
    borderColor: tokens.line,
    paddingHorizontal: 12,
    paddingVertical: 10,
    gap: 8,
    shadowColor: "#000",
    shadowOpacity: 0.14,
    shadowRadius: 12,
    shadowOffset: { width: 0, height: 4 },
    elevation: 6,
  },
  topRow: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    gap: 8,
  },
  speedLabel: {
    color: tokens.ink,
    fontSize: 13,
    fontWeight: "700",
  },
  progressLabel: {
    flex: 1,
    textAlign: "center",
    color: "#636366",
    fontSize: 12,
    fontWeight: "500",
  },
  controlsRow: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    gap: 6,
  },
  transportGroup: {
    flexDirection: "row",
    alignItems: "center",
    gap: 4,
  },
  stepperGroup: {
    flexDirection: "row",
    alignItems: "center",
    gap: 4,
  },
  togglesGroup: {
    flexDirection: "row",
    alignItems: "center",
    gap: 4,
  },
  iconButton: {
    minWidth: 34,
    minHeight: 34,
    borderRadius: 17,
    alignItems: "center",
    justifyContent: "center",
  },
  iconLabel: {
    color: tokens.ink,
    fontSize: 18,
    fontWeight: "600",
  },
  playButton: {
    minWidth: 38,
    minHeight: 38,
    borderRadius: 19,
    backgroundColor: tokens.ink,
    alignItems: "center",
    justifyContent: "center",
  },
  playLabel: {
    color: tokens.paper,
    fontSize: 15,
    fontWeight: "700",
  },
  pillButton: {
    minWidth: 32,
    minHeight: 32,
    borderRadius: 8,
    borderWidth: 1,
    borderColor: tokens.line,
    alignItems: "center",
    justifyContent: "center",
  },
  pillText: {
    color: tokens.ink,
    fontSize: 16,
    fontWeight: "700",
  },
  togglePill: {
    paddingHorizontal: 9,
    minHeight: 32,
    borderRadius: 10,
    borderWidth: 1,
    borderColor: tokens.line,
    alignItems: "center",
    justifyContent: "center",
  },
  togglePillOn: {
    backgroundColor: "#4353FF",
    borderColor: "#4353FF",
  },
  toggleText: {
    color: tokens.ink,
    fontSize: 12,
    fontWeight: "600",
  },
  toggleTextOn: {
    color: "#FFFFFF",
  },
});
