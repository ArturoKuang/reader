import { Pressable, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { formatDuration } from "../../shared/ttsPlanner";
import { Glass } from "../Glass";
import { homeKind } from "../homeLayout";
import { Icon } from "../Icon";
import { layout, PaperAction, typeRamp } from "../Paper";
import { useTheme } from "../ThemeContext";
import { PlaceLabel } from "./ReaderChrome";

export interface TtsPlayerState {
  playing: boolean;
  /** The voice has been heard, so this is not only a wish. */
  speaking: boolean;
  elapsedSeconds: number;
  totalSeconds: number;
  rate: number;
  /** Shown over the player when the page itself does not say it. */
  caption?: string;
  error?: string | null;
}

const android = homeKind === "android";

/** Listening keeps to one row, so the page is still for reading. */
export function TTSPlayerBar({ state, place, bookmarked, onPlayPause, onBack, onForward, onExplain, onCycleSpeed, onClose }: {
  state: TtsPlayerState;
  /** Where the reader is, while the controls are showing. */
  place?: string;
  bookmarked?: boolean;
  onPlayPause: () => void;
  onBack: () => void;
  onForward: () => void;
  /** Absent when nothing is being read. */
  onExplain?: () => void;
  onCycleSpeed: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const { playing, speaking, error, caption } = state;
  const text = (id: string, value: string, color: string) => (
    <Text testID={id} numberOfLines={error ? undefined : 1} style={[typeRamp.meta, styles.caption, { color }]}>{value}</Text>
  );
  const controls = (
    <>
      <Pressable testID="tts-speed" accessibilityRole="button" accessibilityLabel={`Playback speed ${state.rate}x`} onPress={onCycleSpeed} style={styles.button}>
        <Text maxFontSizeMultiplier={1.2} style={[typeRamp.label, styles.numbers, { color: palette.ink }]}>{state.rate.toFixed(2).replace(/\.?0+$/, "")}×</Text>
      </Pressable>
      <PaperAction testID="tts-back" label="Back a sentence" icon="sentenceBack" iconOnly color={palette.ink} onPress={onBack} />
      <Pressable testID="tts-play-pause" accessibilityRole="button" accessibilityLabel={playing ? "Pause Read Aloud" : "Play Read Aloud"}
        onPress={onPlayPause} style={[styles.button, android && [styles.play, { backgroundColor: palette.accent }]]}>
        <Icon name={playing ? "pause" : "play"} size={android ? 22 : 26} filled color={android ? palette.accentInk : palette.ink} />
      </Pressable>
      <PaperAction testID="tts-forward" label="Forward a sentence" icon="sentenceNext" iconOnly color={palette.ink} onPress={onForward} />
      <Pressable testID="tts-explain" accessibilityRole="button" accessibilityState={{ disabled: !onExplain }} disabled={!onExplain}
        onPress={onExplain} style={[styles.explain, !onExplain && styles.dim]}>
        <Text maxFontSizeMultiplier={1.2} style={[typeRamp.label, { color: palette.ink }]}>Explain this</Text>
      </Pressable>
      <PaperAction testID="tts-close" label="Stop listening" icon="close" iconOnly color={palette.ink} onPress={onClose} />
    </>
  );
  return (
    <View style={styles.stack}>
      {error || caption || place ? (
        <PlaceLabel text={error ? undefined : place} bookmarked={bookmarked}>
          {error ? text("tts-error", error, palette.statusError)
            : caption ? text("tts-caption", caption, palette.muted)
            : text(speaking ? "tts-speaking" : "tts-time", `${formatDuration(state.totalSeconds - state.elapsedSeconds)} left`, palette.muted)}
        </PlaceLabel>
      ) : null}
      {android ? (
        <View testID="tts-player-bar" style={[styles.bar, { backgroundColor: palette.bar, paddingBottom: insets.bottom + 10 }]}>{controls}</View>
      ) : <View testID="tts-player-bar"><Glass style={styles.player}>{controls}</Glass></View>}
    </View>
  );
}

const styles = StyleSheet.create({
  stack: { alignSelf: "stretch", alignItems: "center", gap: 10 },
  caption: { flexShrink: 1, fontVariant: ["tabular-nums"], paddingVertical: 5 },
  numbers: { fontVariant: ["tabular-nums"] },
  player: { flexDirection: "row", alignItems: "center", borderRadius: 99, paddingHorizontal: 8, paddingVertical: 5 },
  bar: { alignSelf: "stretch", flexDirection: "row", alignItems: "center", justifyContent: "space-around", paddingTop: 10, paddingHorizontal: 8 },
  button: { minWidth: layout.target, minHeight: 46, alignItems: "center", justifyContent: "center" },
  play: { width: 52, minHeight: 44, borderRadius: 16 },
  explain: { minHeight: 46, justifyContent: "center", paddingHorizontal: 7 },
  dim: { opacity: 0.45 },
});
