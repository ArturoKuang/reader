import { Icon } from "../Icon";
import { Pressable, StyleSheet, Text, View } from "react-native";
import { formatDuration } from "../../shared/ttsPlanner";
import { useTheme } from "../ThemeProvider";

export interface TtsPlayerState {
  visible: boolean;
  playing: boolean;
  speaking: boolean;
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
  const fraction = state.totalSeconds > 0 ? Math.min(1, state.elapsedSeconds / state.totalSeconds) : 0;

  return (
    <View
      testID="tts-player-bar"
      style={[
        styles.bar,
        { backgroundColor: palette.playerSurface, borderColor: palette.playerBorder },
      ]}
    >
      <View style={styles.topRow}>
        <Text testID={state.error ? "tts-error" : state.speaking ? "tts-speaking" : "tts-preview"} style={[styles.preview, { color: state.error ? palette.statusError : palette.ink }]} numberOfLines={state.error ? undefined : 2}>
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
          <Icon name="close" />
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
          <Icon name="rewind" size={30} />
          <Text style={[styles.ctrlLabel, { color: palette.ink }]}>15</Text>
        </Pressable>

        <Pressable
          testID="tts-play-pause"
          accessibilityRole="button"
          accessibilityLabel={state.playing ? "Pause Read Aloud" : "Play Read Aloud"}
          onPress={onPlayPause}
          style={[styles.playBtn, { backgroundColor: palette.accent }]}
        >
          <Icon name={state.playing ? "pause" : "play"} filled color={palette.accentInk} />
        </Pressable>

        <Pressable
          testID="tts-skip-forward"
          accessibilityRole="button"
          accessibilityLabel="Skip forward 15 seconds"
          onPress={onSkipForward}
          style={styles.ctrlBtn}
        >
          <Icon name="forward" size={30} />
          <Text style={[styles.ctrlLabel, { color: palette.ink }]}>15</Text>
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
    paddingHorizontal: 16,
    paddingBottom: 8,
    borderTopWidth: StyleSheet.hairlineWidth,
    gap: 8,
  },
  topRow: { flexDirection: "row", alignItems: "center", gap: 8 },
  preview: { flex: 1, fontSize: 15, lineHeight: 20 },
  time: { fontSize: 12, fontVariant: ["tabular-nums"] },
  closeBtn: { minWidth: 48, minHeight: 48, alignItems: "center", justifyContent: "center" },
  track: { height: 3, borderRadius: 2, overflow: "hidden" },
  fill: { height: 3, borderRadius: 2 },
  controls: { flexDirection: "row", flexWrap: "wrap", alignItems: "center", justifyContent: "space-between" },
  ctrlBtn: {
    minWidth: 48,
    minHeight: 48,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 4,
  },
  speedLabel: { fontSize: 15, fontWeight: "700", fontVariant: ["tabular-nums"] },
  ctrlLabel: { position: "absolute", fontSize: 11, fontWeight: "600", fontVariant: ["tabular-nums"] },
  followLabel: { fontSize: 14, fontWeight: "600" },
  playBtn: {
    width: 52,
    height: 52,
    borderRadius: 26,
    alignItems: "center",
    justifyContent: "center",
  },
});
