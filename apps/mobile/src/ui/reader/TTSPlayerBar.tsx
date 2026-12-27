import { layout, PaperAction, typeRamp } from "../Paper";
import { Icon } from "../Icon";
import { Pressable, StyleSheet, Text, View } from "react-native";
import { formatDuration } from "../../shared/ttsPlanner";
import { useTheme } from "../ThemeProvider";

export interface TtsPlayerState {
  visible: boolean;
  playing: boolean;
  speaking: boolean;
  elapsedSeconds: number;
  totalSeconds: number;
  rate: number;
  previewText: string;
  error?: string | null;
}

export function TTSPlayerBar({ state, onPlayPause, onBack, onForward, onExplain, onCycleSpeed, onClose }: {
  state: TtsPlayerState;
  onPlayPause: () => void;
  onBack: () => void;
  onForward: () => void;
  /** Absent when nothing is being read. */
  onExplain?: () => void;
  onCycleSpeed: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const { elapsedSeconds, totalSeconds } = state;
  const fraction = totalSeconds > 0 ? Math.min(1, elapsedSeconds / totalSeconds) : 0;

  return (
    <View testID="tts-player-bar" style={{ backgroundColor: palette.playerSurface }}>
      <View accessible={false} importantForAccessibility="no-hide-descendants" style={[styles.track, { backgroundColor: palette.line }]}>
        <View style={[styles.done, { backgroundColor: palette.ink, width: `${fraction * 100}%` }]} />
      </View>
      <View style={styles.row}>
        <Text testID={state.error ? "tts-error" : state.speaking ? "tts-speaking" : "tts-preview"} numberOfLines={state.error ? undefined : 1}
          style={[typeRamp.meta, styles.preview, { color: state.error ? palette.statusError : palette.muted }]}>
          {state.error || state.previewText || "Read Aloud"}
        </Text>
        <Text testID="tts-time" style={[typeRamp.meta, styles.numbers, { color: palette.muted }]}>
          {formatDuration(totalSeconds - elapsedSeconds)} left
        </Text>
        <PaperAction testID="tts-close" label="Stop listening" icon="close" iconOnly color={palette.ink} onPress={onClose} />
      </View>
      <View style={styles.controls}>
        <Pressable testID="tts-speed" accessibilityRole="button" accessibilityLabel={`Playback speed ${state.rate}x`} onPress={onCycleSpeed} style={styles.button}>
          <Text style={[typeRamp.label, styles.numbers, { color: palette.ink }]}>{state.rate.toFixed(2).replace(/\.?0+$/, "")}×</Text>
        </Pressable>
        <PaperAction testID="tts-back" label="Back a sentence" icon="sentenceBack" iconOnly color={palette.ink} onPress={onBack} />
        <Pressable testID="tts-play-pause" accessibilityRole="button" accessibilityLabel={state.playing ? "Pause Read Aloud" : "Play Read Aloud"}
          onPress={onPlayPause} style={[styles.play, { backgroundColor: palette.ink }]}>
          <Icon name={state.playing ? "pause" : "play"} filled color={palette.paper} />
        </Pressable>
        <PaperAction testID="tts-forward" label="Forward a sentence" icon="sentenceNext" iconOnly color={palette.ink} onPress={onForward} />
        <PaperAction testID="tts-explain" label="Explain this" color={palette.ink} disabled={!onExplain} onPress={() => onExplain?.()} />
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  track: { height: 2 },
  done: { height: 2 },
  row: { flexDirection: "row", alignItems: "center", gap: 8, paddingLeft: layout.inset, paddingRight: 6 },
  preview: { flex: 1 },
  numbers: { fontVariant: ["tabular-nums"] },
  controls: { flexDirection: "row", flexWrap: "wrap", alignItems: "center", justifyContent: "space-between", paddingHorizontal: layout.inset, paddingBottom: 8 },
  button: { minWidth: layout.target, minHeight: layout.target, alignItems: "center", justifyContent: "center" },
  play: { width: 52, height: 52, borderRadius: 26, alignItems: "center", justifyContent: "center" },
});
