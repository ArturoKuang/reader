import { ActivityIndicator, Pressable, StyleSheet, Text, View } from "react-native";
import { Icon } from "../Icon";
import { PronounceWord } from "../PronounceWord";
import { cardPalette, tokens } from "../tokens";
import { serif } from "../typography";

export type LookupViewState =
  | {
      status: "loading";
      word: string;
      wordId: string;
      sentence: string;
      locationLabel: string;
      lookupCount: number;
      learned: boolean;
      canUndo: boolean;
    }
  | {
      status: "ready";
      word: string;
      wordId: string;
      pronunciation?: string;
      partOfSpeech?: string;
      definition: string;
      sentence: string;
      locationLabel: string;
      lookupCount: number;
      learned: boolean;
      canUndo: boolean;
    }
  | {
      status: "fallback";
      word: string;
      wordId: string;
      sentence: string;
      locationLabel: string;
      lookupCount: number;
      learned: boolean;
      canUndo: boolean;
    };

export function LookupSheet({
  state, paper, onAsk, canPronounce,
  onRefresh,
  onUndoSave,
  onToggleLearned,
  onClose,
}: {
  state: LookupViewState;
  paper: string;
  canPronounce: boolean;
  onAsk: () => void;
  onRefresh: () => void;
  onUndoSave: () => void;
  onToggleLearned: () => void;
  onClose: () => void;
}) {
  const colors = cardPalette(paper);
  const ink = { color: colors.wordInk };
  const pronunciation = state.status === "ready" ? state.pronunciation : undefined;
  return (
    <View testID="lookup-sheet">
      <View style={styles.header}>
        <Text testID="lookup-word" style={[styles.headword, ink]} numberOfLines={2}>{state.word}</Text>
        <Pressable testID="lookup-refresh" accessibilityRole="button" accessibilityLabel="Refresh definition"
          onPress={onRefresh} disabled={state.status === "loading"} style={styles.button}>
          <Text style={[styles.icon, ink]}>↻</Text>
        </Pressable>
        <Pressable testID="lookup-close" accessibilityRole="button" accessibilityLabel="Close lookup"
          onPress={onClose} style={styles.button}>
          <Icon name="close" size={18} color={colors.wordInk} />
        </Pressable>
      </View>
      <View style={styles.details}>
        {state.status === "ready" && state.partOfSpeech ? (
          <Text style={[styles.pos, { color: colors.muted }]}>{state.partOfSpeech}</Text>
        ) : null}
        {canPronounce ? (
          <PronounceWord word={state.word} pronunciation={pronunciation} color={colors.wordInk} />
        ) : pronunciation ? <Text style={{ color: colors.muted }}>{pronunciation}</Text> : null}
        <Text style={{ color: colors.muted }}>Saved{state.lookupCount > 1 ? " · " + state.lookupCount + "×" : ""}</Text>
      </View>
      <View style={styles.body}>
        {state.status === "loading" ? (
          <View style={styles.details}>
            <ActivityIndicator size="small" color={colors.wordInk} />
            <Text accessibilityLiveRegion="polite" style={ink}>Looking up “{state.word}”…</Text>
          </View>
        ) : state.status === "ready" ? (
          <Text testID="lookup-definition" style={[styles.definition, { color: colors.ink }]}>{state.definition}</Text>
        ) : (
          <Text testID="lookup-fallback" style={ink}>No definition available for “{state.word}”. Saved to your word list.</Text>
        )}
        {state.sentence ? (
          <Text style={[styles.sentence, { color: colors.ink, borderColor: colors.wordEdge }]}>
            “{state.sentence}”{state.locationLabel ? " · " + state.locationLabel : ""}
          </Text>
        ) : null}
      </View>
      <Pressable testID="lookup-ask" accessibilityRole="button" onPress={onAsk}
        style={[styles.button, styles.ask, { borderColor: colors.wordEdge }]}>
        <Text style={[styles.label, ink]}>Explain in context</Text>
      </Pressable>
      <View style={styles.footer}>
        {state.canUndo ? (
          <Pressable testID="lookup-undo-save" accessibilityRole="button" onPress={onUndoSave} style={styles.button}>
            <Text style={[styles.label, { color: colors.muted }]}>Undo save</Text>
          </Pressable>
        ) : null}
        <Pressable testID="lookup-toggle-learned" accessibilityRole="button" onPress={onToggleLearned} style={styles.button}>
          <Text style={[styles.label, ink]}>{state.learned ? "Learned ✓" : "Mark learned"}</Text>
        </Pressable>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  header: { flexDirection: "row", alignItems: "center", marginRight: -9 },
  headword: { flex: 1, fontFamily: serif, fontSize: 26, fontWeight: "600" },
  button: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, alignItems: "center", justifyContent: "center" },
  icon: { fontSize: 21 },
  label: { fontSize: 14, fontWeight: "600" },
  details: { flexDirection: "row", flexWrap: "wrap", gap: 10, alignItems: "center" },
  pos: { fontFamily: serif, fontSize: 16, fontStyle: "italic" },
  body: { paddingVertical: 11, gap: 10 },
  definition: { fontFamily: serif, fontSize: 18, lineHeight: 25 },
  sentence: { fontFamily: serif, fontStyle: "italic", fontSize: 16, lineHeight: 22, borderLeftWidth: 2, paddingLeft: 10 },
  ask: { borderRadius: 10, borderWidth: 1 },
  footer: { flexDirection: "row", flexWrap: "wrap", alignItems: "center", justifyContent: "space-between" },
});
