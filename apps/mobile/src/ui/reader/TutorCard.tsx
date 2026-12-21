import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useRef, useState } from "react";
import { Keyboard, StyleSheet, Text, TextInput, View } from "react-native";
import { QUESTION_LIMIT, STUDIO_KEY, studioRequest, tutorPayload, type TutorPassage, type TutorTurn } from "../../reader/studioTutor";
import { Icon } from "../Icon";
import { layout, PaperAction, typeRamp } from "../Paper";
import { cardPalette } from "../tokens";

interface TutorProps extends TutorPassage {
  onClose: () => void;
  onSave: (note: string) => void;
  paper: string;
}

export function TutorCard(props: TutorProps) {
  const { quote, word, onClose, onSave, paper, locationLabel } = props;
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
        <Icon name="spark" size={15} color={colors.noteInk} />
        <Text style={[styles.title, accent]} numberOfLines={1}>
          Mac Studio tutor{locationLabel ? <Text style={styles.location}> · {locationLabel}</Text> : null}
        </Text>
        <PaperAction label="Close tutor" icon="close" iconOnly color={colors.noteInk} onPress={() => { stop(); onClose(); }} />
      </View>
      <Text style={[styles.quote, accent]} numberOfLines={2}>{word || quote}</Text>
      {origin === undefined ? (
        <Text style={[styles.help, ink]}>Loading settings…</Text>
      ) : !origin ? (
        <Text style={[styles.help, ink]}>
          Connect your Mac over Tailscale in Library → Settings → Mac Studio tutor. You can still read and take notes offline.
        </Text>
      ) : (
        <>
          {turn ? (
            <>
              <Text style={[styles.help, accent]}>{turn.question}</Text>
              <Text selectable accessibilityLiveRegion="polite" style={[styles.answer, ink]}>{turn.answer}</Text>
              <View style={styles.actions}>
                <PaperAction label="Add to note…" icon="note" color={colors.noteInk}
                  disabled={busy} onPress={() => onSave(turn.answer)} />
              </View>
            </>
          ) : (
            <Text style={[styles.help, { color: colors.muted }]}>
              Asking sends the passage, nearby text, title, location and question to your Mac and its AI provider. Follow-ups include the last exchange.
            </Text>
          )}
          <TextInput
            style={[styles.input, ink, { borderBottomColor: colors.noteEdge }]}
            accessibilityLabel="Question about this passage" editable={!busy}
            placeholder={turn ? "Ask a follow-up…" : "What would you like to understand?"}
            placeholderTextColor={colors.muted} selectionColor={colors.noteInk}
            multiline maxLength={QUESTION_LIMIT}
            value={question} onChangeText={(text) => { setQuestion(text); setError(""); }}
          />
          {error ? <Text accessibilityRole="alert" style={[styles.help, { color: colors.error }]}>{error}</Text> : null}
          <View style={[styles.actions, styles.controls]}>
            {busy ? (
              <>
                <Text accessibilityLiveRegion="polite" style={[typeRamp.meta, accent]}>Asking Mac Studio…</Text>
                <PaperAction label="Stop" color={colors.noteInk} onPress={stop} />
              </>
            ) : question.trim() ? (
              <PaperAction label={error ? "Retry" : "Send question"} icon="arrow" color={colors.noteInk}
                onPress={() => void ask(question)} />
            ) : (
              <>
                <PaperAction label="Explain simply" color={colors.noteInk}
                  onPress={() => void ask(word ? "What does this word mean in this passage?" : "Explain this passage in plain language.")} />
                <PaperAction label="Give an example" color={colors.noteInk}
                  onPress={() => void ask("Give me a concrete example of this idea.")} />
              </>
            )}
          </View>
        </>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  header: { flexDirection: "row", gap: 6, alignItems: "center", marginRight: -10 },
  title: { ...typeRamp.meta, fontWeight: "600", flex: 1 },
  location: { fontWeight: "400" },
  quote: { ...typeRamp.note, fontSize: 18, lineHeight: 24 },
  answer: { ...typeRamp.passage, marginTop: 6 },
  help: { ...typeRamp.meta, marginTop: 7 },
  actions: { flexDirection: "row", flexWrap: "wrap", alignItems: "center", columnGap: layout.gap },
  controls: { justifyContent: "space-between", marginBottom: -10 },
  input: {
    ...typeRamp.body, paddingHorizontal: 0, paddingVertical: 8, minHeight: layout.target, maxHeight: 126,
    marginTop: 5, borderBottomWidth: layout.hairline,
  },
});
