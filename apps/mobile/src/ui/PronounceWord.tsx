import { useEffect, useRef, useState } from "react";
import { AppState, Pressable, StyleSheet, Text, View } from "react-native";
import * as Speech from "expo-speech";
import { Icon } from "./Icon";
import { layout, typeRamp } from "./Paper";

// Multiple bubbles may be open, but only the latest tap owns pronunciation.
let stopActive: (() => void) | undefined;

/** Release the shared speech engine before a closing card finishes animating. */
export function stopPronunciation() {
  stopActive?.();
}

type SpeechState = "idle" | "playing" | "failed";

/** Says one word. Anything still being said stops first. Returns how to stop it. */
export function speakWord(word: string, changed: (state: SpeechState) => void): () => void {
  stopActive?.();
  changed("playing");
  let submitted = false;
  function finish(next: "idle" | "failed") {
    if (stopActive !== stop) return;
    stopActive = undefined;
    subscription.remove();
    clearTimeout(timeout);
    changed(next);
  }
  function stop() {
    if (stopActive !== stop) return;
    finish("idle");
    if (submitted) void Speech.stop().catch(() => {});
  }
  stopActive = stop;
  const subscription = AppState.addEventListener("change", (status) => {
    if (status !== "active") stop();
  });
  const timeout = setTimeout(() => finish("failed"), 12000);
  void Speech.getAvailableVoicesAsync().then((voices) => {
    if (stopActive !== stop) return;
    if (!voices.length) return finish("failed");
    submitted = true;
    Speech.speak(word, {
      onStart: () => clearTimeout(timeout),
      onDone: () => finish("idle"),
      onStopped: () => finish("idle"),
      onError: () => finish("failed"),
    });
  }).catch(() => finish("failed"));
  return stop;
}

interface Props {
  word: string;
  pronunciation?: string;
  color: string;
}

export function PronounceWord(props: Props) {
  return <PronunciationControl key={props.word} {...props} />;
}

function PronunciationControl({ word, pronunciation, color }: Props) {
  const [state, setState] = useState<SpeechState>("idle");
  const cancel = useRef<(() => void) | null>(null);

  useEffect(() => () => cancel.current?.(), []);

  function toggle() {
    if (cancel.current) return cancel.current();
    cancel.current = speakWord(word, (next) => {
      if (next !== "playing") cancel.current = null;
      setState(next);
    });
  }

  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={state === "playing" ? "Stop pronunciation" : `Hear ${word}`}
      onPress={toggle}
      style={styles.sound}
    >
      <View style={styles.disc}>
        <View style={[styles.tint, { backgroundColor: color }]} />
        <Icon name={state === "playing" ? "pause" : "speaker"} color={color} size={17} />
      </View>
      <Text style={[styles.label, { color }]} accessibilityLiveRegion="polite">
        {state === "failed" ? "Voice unavailable · Retry" : pronunciation || "Listen"}
      </Text>
    </Pressable>
  );
}

const styles = StyleSheet.create({
  sound: { flexDirection: "row", alignItems: "center", gap: 7, minHeight: layout.target, minWidth: layout.target, maxWidth: "100%" },
  disc: { width: 30, height: 30, justifyContent: "center", alignItems: "center" },
  tint: { ...StyleSheet.absoluteFill, borderRadius: 15, opacity: 0.09 },
  label: { ...typeRamp.meta, fontSize: 15, lineHeight: 21, flexShrink: 1 },
});
