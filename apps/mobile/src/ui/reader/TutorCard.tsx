import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useRef, useState } from "react";
import { Keyboard, Platform, Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import { QUESTION_LIMIT, STUDIO_KEY, studioRequest, tutorPayload, type TutorPassage, type TutorTurn } from "../../reader/studioTutor";
import { Icon } from "../Icon";
import { cardPalette } from "../tokens";

interface TutorProps extends TutorPassage {
  onClose: () => void;
  onSave: (note: string) => void;
  paper: string;
}

function TutorAction({ label, onPress, color, disabled = false }: {
  label: string; onPress: () => void; color: string; disabled?: boolean;
}) {
  return (
    <Pressable accessibilityRole="button" accessibilityState={{ disabled }} disabled={disabled} onPress={onPress} style={styles.action}>
      <Text style={[styles.label, { color }]}>{label}</Text>
    </Pressable>
  );
}

export function TutorCard(props: TutorProps) {
  const { quote, word, onClose, onSave, paper } = props;
  const colors = cardPalette(paper);
  const ink = { color: colors.ink };
  const accent = { color: colors.noteInk };
  const [origin, setOrigin] = useState<string | null>();
  const [turn, setTurn] = useState<TutorTurn>();
  const [question, setQuestion] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const active = useRef<AbortController | null>(null);
  useEffect(() => {
    let mounted = true;
    void AsyncStorage.getItem(STUDIO_KEY).then((address) => {
      if (mounted) setOrigin(address);
    }).catch(() => { if (mounted) setOrigin(null); });
    return () => { mounted = false; active.current?.abort(); };
  }, []);

  function stop() {
    active.current?.abort();
    active.current = null;
    setBusy(false);
  }

  async function ask(text: string) {
    const prompt = text.trim();
    if (!origin || !prompt || active.current) return;
    Keyboard.dismiss();
    const request = new AbortController();
    active.current = request;
    setQuestion(prompt);
    setError("");
    setBusy(true);
    try {
      const answer = await studioRequest(origin, tutorPayload(props, prompt, turn), request.signal);
      if (!request.signal.aborted) {
        setTurn({ question: prompt, answer });
        setQuestion("");
      }
    } catch (reason) {
      if (!request.signal.aborted) setError(reason instanceof Error ? reason.message : "Couldn’t reach the tutor.");
    } finally {
      if (active.current === request) {
        active.current = null;
        setBusy(false);
      }
    }
  }

  return (
    <View testID="tutor-card">
      <View style={styles.header}>
        <Icon name="spark" size={16} color={colors.noteInk} />
        <Text style={[styles.title, accent]}>Mac Studio tutor</Text>
        <Pressable style={styles.close} accessibilityRole="button" accessibilityLabel="Close tutor" onPress={() => { stop(); onClose(); }}>
          <Icon name="close" color={colors.noteInk} />
        </Pressable>
      </View>
      <Text style={[styles.quote, ink]} numberOfLines={3}>{word || quote}</Text>
      {origin === null ? (
        <Text style={[styles.help, ink]}>Open Library → Settings → Mac Studio tutor to connect over Tailscale. You can keep reading and taking notes offline.</Text>
      ) : origin ? (
        <>
          {turn ? (
            <View>
              <Text style={[styles.help, accent]}>{turn.question}</Text>
              <Text selectable accessibilityLiveRegion="polite" style={[styles.answer, ink]}>{turn.answer}</Text>
              <TutorAction label="Add to note…" color={busy ? colors.muted : colors.noteInk} disabled={busy} onPress={() => onSave(turn.answer)} />
            </View>
          ) : (
            <Text style={[styles.help, { color: colors.muted }]}>Sends this passage, nearby text, title, location and question to your Mac and its AI provider. Follow-ups include the previous exchange.</Text>
          )}
          <TextInput
            style={[styles.input, ink, { borderColor: colors.noteEdge, backgroundColor: paper }]}
            accessibilityLabel="Question about this passage" editable={!busy}
            placeholder={turn ? "Ask a follow-up…" : "What would you like to understand?"}
            placeholderTextColor={colors.muted} multiline maxLength={QUESTION_LIMIT}
            value={question} onChangeText={(text) => { setQuestion(text); setError(""); }}
          />
          {error ? <Text accessibilityRole="alert" style={[styles.help, { color: colors.error }]}>{error}</Text> : null}
          <View style={styles.controls}>
            {busy ? (
              <>
                <Text accessibilityLiveRegion="polite" style={accent}>Asking Mac Studio…</Text>
                <TutorAction label="Stop" color={colors.noteInk} onPress={stop} />
              </>
            ) : question.trim() ? <TutorAction label={error ? "Retry" : "Send question"} color={colors.noteInk} onPress={() => void ask(question)} /> : (
              <>
                <TutorAction label="Explain simply" color={colors.noteInk} onPress={() => void ask(word ? "What does this word mean in this passage?" : "Explain this passage in plain language.")} />
                <TutorAction label="Give an example" color={colors.noteInk} onPress={() => void ask("Give me a concrete example of this idea.")} />
              </>
            )}
          </View>
        </>
      ) : <Text style={[styles.help, ink]}>Loading settings…</Text>}
    </View>
  );
}

const styles = StyleSheet.create({
  header: { flexDirection: "row", gap: 8, alignItems: "center" },
  close: { width: 44, minHeight: 44, alignItems: "center", justifyContent: "center", marginRight: -10 },
  title: { fontSize: 15, fontWeight: "600", flex: 1 },
  quote: { fontSize: 18, lineHeight: 25, fontFamily: Platform.OS === "ios" ? "Georgia" : "serif", fontStyle: "italic" },
  answer: { marginTop: 8, fontSize: 17, lineHeight: 25 },
  help: { marginTop: 9, fontSize: 14, lineHeight: 20 },
  controls: { flexDirection: "row", flexWrap: "wrap", alignItems: "center", gap: 12, justifyContent: "space-between" },
  input: { fontSize: 16, marginTop: 10, paddingHorizontal: 11, paddingVertical: 10, borderRadius: 10, borderWidth: 1, minHeight: 48, maxHeight: 130 },
  action: { minHeight: 44, justifyContent: "center", alignSelf: "flex-start" },
  label: { fontSize: 15, fontWeight: "600" },
});
