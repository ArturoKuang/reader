import { useState } from "react";
import { ActivityIndicator, Pressable, StyleSheet, Text, View } from "react-native";
import { Icon } from "../Icon";
import { layout, PaperAction, typeRamp } from "../Paper";
import { PronounceWord } from "../PronounceWord";
import { cardPalette } from "../tokens";
import { CardDetails } from "./PassageCard";
import { Quotation } from "../WordBubble";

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
  const [details, setDetails] = useState(false);
  const colors = cardPalette(paper);
  const ink = { color: colors.wordInk };
  const pronunciation = state.status === "ready" ? state.pronunciation : undefined;
  return (
    <View testID="lookup-sheet" style={styles.sheet}>
      <View style={styles.header}>
        <View style={styles.term}>
          <Text testID="lookup-word" style={[styles.headword, ink]}>{state.word}</Text>
          {state.status === "ready" && state.partOfSpeech ? (
            <Text style={[styles.pos, { color: colors.muted }]}>{state.partOfSpeech}</Text>
          ) : null}
          {canPronounce ? (
            <PronounceWord word={state.word} pronunciation={pronunciation} color={colors.wordInk} />
          ) : pronunciation ? <Text style={[typeRamp.meta, { color: colors.muted }]}>{pronunciation}</Text> : null}
        </View>
        <PaperAction testID="lookup-close" label="Close lookup" icon="close" iconOnly color={colors.wordInk} onPress={onClose} />
      </View>
      <View style={styles.body}>
        {state.status === "loading" ? (
          <View style={styles.tools}>
            <ActivityIndicator size="small" color={colors.wordInk} />
            <Text accessibilityLiveRegion="polite" style={[typeRamp.body, ink]}>Looking up “{state.word}”…</Text>
          </View>
        ) : state.status === "ready" ? (
          <Text selectable testID="lookup-definition" style={[typeRamp.passage, { color: colors.ink }]}>{state.definition}</Text>
        ) : (
          <View style={styles.tools}>
            <Text testID="lookup-fallback" style={[typeRamp.body, ink]}>No definition available.</Text>
            <PaperAction testID="lookup-refresh" label="Retry" accessibilityLabel="Refresh definition"
              color={colors.wordInk} onPress={onRefresh} />
          </View>
        )}
      </View>
      <View style={[styles.tools, { borderTopWidth: layout.hairline, borderTopColor: colors.wordEdge }]}>
        <Pressable testID="lookup-more" accessibilityRole="button" accessibilityState={{ expanded: details }}
          accessibilityLabel="Saved in Words" accessibilityHint="Show the source sentence and saved word actions"
          onPress={() => setDetails(!details)} style={styles.disclosure}>
          <Text style={[typeRamp.meta, ink]}>Saved in Words</Text>
          <Icon name={details ? "up" : "down"} color={colors.wordInk} size={15} />
        </Pressable>
        <PaperAction testID="lookup-ask" label="Explain in context" color={colors.wordInk} onPress={onAsk} />
      </View>
      <CardDetails open={details}>
        <View style={[styles.detail, { borderTopColor: colors.wordEdge }]}>
          <Text style={[typeRamp.meta, { color: colors.muted }]}>
            {state.locationLabel ? state.locationLabel + " · " : ""}
            {state.lookupCount === 1 ? "1 lookup" : state.lookupCount + " lookups"}
          </Text>
          {state.sentence ? (
            <Quotation sentence={state.sentence} word={state.word} mark={colors.wordMark} ink={colors.ink} />
          ) : null}
          <View style={styles.tools}>
            <PaperAction testID="lookup-toggle-learned" label={state.learned ? "Learned" : "Mark learned"}
              icon={state.learned ? "check" : undefined} color={colors.wordInk} selected={state.learned} onPress={onToggleLearned} />
            {state.status === "ready" ? (
              <PaperAction testID="lookup-refresh" label="Refresh" accessibilityLabel="Refresh definition"
                color={colors.wordInk} onPress={onRefresh} />
            ) : null}
            {state.canUndo ? (
              <PaperAction testID="lookup-undo-save" label="Undo save" color={colors.wordInk} onPress={onUndoSave} />
            ) : null}
          </View>
        </View>
      </CardDetails>
    </View>
  );
}

const styles = StyleSheet.create({
  sheet: { marginBottom: -10 },
  header: { flexDirection: "row", alignItems: "flex-start", marginRight: -10 },
  term: { flex: 1, minHeight: layout.target, flexDirection: "row", flexWrap: "wrap", columnGap: 9, alignItems: "center" },
  headword: { ...typeRamp.display, fontSize: 31, lineHeight: 37, letterSpacing: -0.8, flexShrink: 1 },
  pos: { ...typeRamp.folio, fontSize: 18, lineHeight: 24 },
  body: { paddingTop: 1, paddingBottom: 8 },
  tools: { flexDirection: "row", flexWrap: "wrap", columnGap: 9, alignItems: "center", justifyContent: "space-between" },
  disclosure: { flexDirection: "row", alignItems: "center", gap: 5, minHeight: layout.target },
  detail: { borderTopWidth: layout.hairline, paddingTop: 9, gap: 6 },
});
