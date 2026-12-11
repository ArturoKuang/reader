import { Pressable, StyleSheet, Text, View } from "react-native";
import { formatDuration } from "../../shared/ttsPlanner";
import { useTheme } from "../ThemeProvider";
import { tokens } from "../tokens";

export interface TtsPlayerState {
  visible: boolean;
  playing: boolean;
  chunkIndex: number;
  totalChunks: number;
  elapsedSeconds: number;
  totalSeconds: number;
  rate: number;
  followAlong: boolean;
  previewText: string;
  error?: string | null;
}

export function TTSPlayerBar({
  state,
  onPlayPause,
  onSkipBack,
  onSkipForward,
  onCycleSpeed,
  onToggleFollow,
  onClose,
}: {
  state: TtsPlayerState;
  onPlayPause: () => void;
  onSkipBack: () => void;
  onSkipForward: () => void;
  onCycleSpeed: () => void;
  onToggleFollow: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const fraction = state.totalChunks > 0 ? Math.min(1, (state.chunkIndex + 1) / state.totalChunks) : 0;

  return (
    <View
      testID="tts-player-bar"
      style={[
        styles.bar,
        { backgroundColor: palette.playerSurface, borderColor: palette.playerBorder },
      ]}
    >
      <View style={styles.topRow}>
        <Text style={[styles.preview, { color: palette.ink }]} numberOfLines={1}>
          {state.error || state.previewText || "Read Aloud"}
        </Text>
        <Text testID="tts-time" style={[styles.time, { color: palette.inkSecondary }]}>
          {formatDuration(state.elapsedSeconds)} / {formatDuration(state.totalSeconds)}
        </Text>
        <Pressable
          testID="tts-close"
          accessibilityRole="button"
          accessibilityLabel="Close Read Aloud"
          onPress={onClose}
          style={styles.closeBtn}
        >
          <Text style={[styles.closeLabel, { color: palette.inkSecondary }]}>✕</Text>
        </Pressable>
      </View>

      <View style={[styles.track, { backgroundColor: palette.subtle }]}>
        <View style={[styles.fill, { width: `${Math.round(fraction * 100)}%`, backgroundColor: palette.accent }]} />
      </View>

      <View style={styles.controls}>
        <Pressable
          testID="tts-speed"
          accessibilityRole="button"
          accessibilityLabel={`Playback speed ${state.rate}x`}
          onPress={onCycleSpeed}
          style={styles.ctrlBtn}
        >
          <Text style={[styles.speedLabel, { color: palette.ink }]}>{state.rate.toFixed(2).replace(/\.00$/, "")}×</Text>
        </Pressable>

        <Pressable
          testID="tts-skip-back"
          accessibilityRole="button"
          accessibilityLabel="Skip back 15 seconds"
          onPress={onSkipBack}
          style={styles.ctrlBtn}
        >
          <Text style={[styles.ctrlLabel, { color: palette.ink }]}>↺ 15</Text>
        </Pressable>

        <Pressable
          testID="tts-play-pause"
          accessibilityRole="button"
          accessibilityLabel={state.playing ? "Pause Read Aloud" : "Play Read Aloud"}
          onPress={onPlayPause}
          style={[styles.playBtn, { backgroundColor: palette.accent }]}
        >
          <Text style={[styles.playLabel, { color: palette.accentInk }]}>{state.playing ? "❚❚" : "▶"}</Text>
        </Pressable>

        <Pressable
          testID="tts-skip-forward"
          accessibilityRole="button"
          accessibilityLabel="Skip forward 15 seconds"
          onPress={onSkipForward}
          style={styles.ctrlBtn}
        >
          <Text style={[styles.ctrlLabel, { color: palette.ink }]}>15 ↻</Text>
        </Pressable>

        <Pressable
          testID="tts-follow"
          accessibilityRole="button"
          accessibilityState={{ selected: state.followAlong }}
          accessibilityLabel={state.followAlong ? "Follow along enabled" : "Follow along disabled"}
          onPress={onToggleFollow}
          style={[styles.ctrlBtn, state.followAlong && { backgroundColor: palette.subtle, borderRadius: 8 }]}
        >
          <Text style={[styles.followLabel, { color: state.followAlong ? palette.accent : palette.inkSecondary }]}>
            Follow
          </Text>
        </Pressable>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  bar: {
    marginHorizontal: 12,
    marginBottom: 8,
    paddingHorizontal: 12,
    paddingVertical: 10,
    borderRadius: 16,
    borderWidth: 1,
    gap: 8,
  },
  topRow: { flexDirection: "row", alignItems: "center", gap: 8 },
  preview: { flex: 1, fontSize: 13, fontWeight: "500" },
  time: { fontSize: 12, fontVariant: ["tabular-nums"] },
  closeBtn: { minWidth: 32, minHeight: 32, alignItems: "center", justifyContent: "center" },
  closeLabel: { fontSize: 15 },
  track: { height: 3, borderRadius: 2, overflow: "hidden" },
  fill: { height: 3, borderRadius: 2 },
  controls: { flexDirection: "row", alignItems: "center", justifyContent: "space-between" },
  ctrlBtn: {
    minWidth: tokens.touchTarget,
    minHeight: tokens.touchTarget,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 6,
  },
  speedLabel: { fontSize: 13, fontWeight: "700", fontVariant: ["tabular-nums"] },
  ctrlLabel: { fontSize: 13, fontWeight: "600", fontVariant: ["tabular-nums"] },
  followLabel: { fontSize: 12, fontWeight: "600" },
  playBtn: {
    width: tokens.touchTarget,
    height: tokens.touchTarget,
    borderRadius: 22,
    alignItems: "center",
    justifyContent: "center",
  },
  playLabel: { fontSize: 16, fontWeight: "700" },
});
