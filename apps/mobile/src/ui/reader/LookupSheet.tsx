import { ActivityIndicator, Pressable, ScrollView, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { useTheme } from "../ThemeProvider";
import { tokens } from "../tokens";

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
      explanation?: string;
      explanationProvider?: string;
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
  state,
  onRefresh,
  onUndoSave,
  onToggleLearned,
  onAskAI,
  onClose,
}: {
  state: LookupViewState;
  onRefresh: () => void;
  onUndoSave: () => void;
  onToggleLearned: () => void;
  onAskAI: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();

  return (
    <View style={styles.overlay} pointerEvents="box-none">
      <Pressable
        testID="lookup-sheet-backdrop"
        accessibilityLabel="Dismiss word lookup"
        onPress={onClose}
        style={[styles.backdrop, { backgroundColor: palette.backdrop }]}
      />
      <View
        testID="lookup-sheet"
        style={[
          styles.sheet,
          { backgroundColor: palette.paper, borderTopColor: palette.line, paddingBottom: Math.max(insets.bottom, 16) },
        ]}
      >
        <View style={[styles.handle, { backgroundColor: palette.line }]} />
        <View style={[styles.header, { borderBottomColor: palette.line }]}>
          <View style={styles.headwordWrap}>
            <Text testID="lookup-word" style={[styles.headword, { color: palette.ink }]} numberOfLines={2}>
              {state.word}
            </Text>
            {state.status === "ready" && state.partOfSpeech ? (
              <Text style={[styles.pos, { color: palette.inkSecondary }]}>{state.partOfSpeech}</Text>
            ) : null}
            {state.status === "ready" && state.pronunciation ? (
              <Text style={[styles.phonetic, { color: palette.muted }]}>{state.pronunciation}</Text>
            ) : null}
            {state.lookupCount > 1 ? (
              <Text style={[styles.countBadge, { color: palette.inkSecondary }]}>{state.lookupCount}×</Text>
            ) : null}
          </View>
          <View style={styles.headerActions}>
            <Pressable
              testID="lookup-refresh"
              accessibilityRole="button"
              accessibilityLabel="Refresh definition"
              onPress={onRefresh}
              style={styles.iconBtn}
            >
              <Text style={[styles.iconText, { color: palette.inkSecondary }]}>↻</Text>
            </Pressable>
            <Pressable
              testID="lookup-close"
              accessibilityRole="button"
              accessibilityLabel="Close lookup"
              onPress={onClose}
              style={styles.iconBtn}
            >
              <Text style={[styles.iconText, { color: palette.inkSecondary }]}>✕</Text>
            </Pressable>
          </View>
        </View>

        <ScrollView style={styles.body} contentContainerStyle={styles.bodyContent}>
          {state.status === "loading" ? (
            <View style={styles.loadingRow}>
              <ActivityIndicator size="small" color={palette.accent} />
              <Text style={[styles.bodyText, { color: palette.inkSecondary }]}>Looking up “{state.word}”…</Text>
            </View>
          ) : null}

          {state.status === "ready" ? (
            <>
              {state.definition ? (
                <Text testID="lookup-definition" style={[styles.definition, { color: palette.ink }]}>
                  {state.definition}
                </Text>
              ) : null}
              {state.explanation ? (
                <View style={styles.ruleBlock}>
                  <View style={[styles.rule, { backgroundColor: palette.ruleAccent }]} />
                  <View style={styles.ruleBody}>
                    <Text style={[styles.contextLabel, { color: palette.inkSecondary }]}>
                      In context{state.explanationProvider ? ` · ${state.explanationProvider}` : ""}
                    </Text>
                    <Text testID="lookup-explanation" style={[styles.bodyText, { color: palette.ink }]}>
                      {state.explanation}
                    </Text>
                  </View>
                </View>
              ) : null}
            </>
          ) : null}

          {state.status === "fallback" ? (
            <Text testID="lookup-fallback" style={[styles.bodyText, { color: palette.inkSecondary }]}>
              No offline dictionary entry found for “{state.word}”. It was still saved to your word list—ask AI for an
              in-context explanation below.
            </Text>
          ) : null}

          {state.sentence ? (
            <View style={styles.ruleBlock}>
              <View style={[styles.rule, { backgroundColor: palette.ruleUser }]} />
              <Text style={[styles.sentence, { color: palette.inkSecondary }]}>
                “{state.sentence}”{state.locationLabel ? ` · ${state.locationLabel}` : ""}
              </Text>
            </View>
          ) : null}
        </ScrollView>

        <View style={[styles.footer, { borderTopColor: palette.line }]}>
          <View style={styles.footerLeft}>
            {state.canUndo ? (
              <Pressable
                testID="lookup-undo-save"
                accessibilityRole="button"
                onPress={onUndoSave}
                style={styles.textBtn}
              >
                <Text style={[styles.footerAction, { color: palette.inkSecondary }]}>Undo save</Text>
              </Pressable>
            ) : null}
            <Pressable
              testID="lookup-toggle-learned"
              accessibilityRole="button"
              onPress={onToggleLearned}
              style={styles.textBtn}
            >
              <Text style={[styles.footerAction, { color: state.learned ? palette.statusReady : palette.ink }]}>
                {state.learned ? "Learned ✓" : "Mark learned"}
              </Text>
            </Pressable>
          </View>
          <Pressable
            testID="lookup-ask-ai"
            accessibilityRole="button"
            onPress={onAskAI}
            style={styles.textBtn}
          >
            <Text style={[styles.footerAction, { color: palette.accent, fontWeight: "600" }]}>Ask AI →</Text>
          </Pressable>
        </View>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  overlay: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0, justifyContent: "flex-end", zIndex: 25 },
  backdrop: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0 },
  sheet: {
    borderTopLeftRadius: tokens.radius.sheet,
    borderTopRightRadius: tokens.radius.sheet,
    borderTopWidth: 1,
    paddingHorizontal: 16,
    paddingTop: 10,
    maxHeight: "76%",
  },
  handle: { width: 36, height: 4, borderRadius: 2, alignSelf: "center", marginBottom: 8 },
  header: {
    flexDirection: "row",
    alignItems: "flex-start",
    justifyContent: "space-between",
    paddingBottom: 10,
    borderBottomWidth: 1,
    gap: 8,
  },
  headwordWrap: { flex: 1, flexDirection: "row", flexWrap: "wrap", alignItems: "baseline", gap: 8 },
  headword: { fontFamily: "serif", fontSize: 21, fontWeight: "700" },
  pos: { fontFamily: "serif", fontStyle: "italic", fontSize: 14 },
  phonetic: { fontSize: 13 },
  countBadge: { fontSize: 12, fontWeight: "600", fontVariant: ["tabular-nums"] },
  headerActions: { flexDirection: "row", alignItems: "center" },
  iconBtn: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, alignItems: "center", justifyContent: "center" },
  iconText: { fontSize: 18 },
  body: { maxHeight: 300 },
  bodyContent: { paddingVertical: 14, gap: 14 },
  loadingRow: { flexDirection: "row", alignItems: "center", gap: 10 },
  definition: { fontFamily: "serif", fontSize: 16, lineHeight: 24 },
  bodyText: { fontSize: 15, lineHeight: 22 },
  ruleBlock: { flexDirection: "row", gap: 10 },
  rule: { width: 2, borderRadius: 1 },
  ruleBody: { flex: 1, gap: 3 },
  contextLabel: { fontSize: 12, fontWeight: "600", textTransform: "uppercase", letterSpacing: 0.3 },
  sentence: { flex: 1, fontFamily: "serif", fontStyle: "italic", fontSize: 14, lineHeight: 21 },
  footer: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    borderTopWidth: 1,
    paddingTop: 8,
  },
  footerLeft: { flexDirection: "row", alignItems: "center", gap: 12 },
  textBtn: { minHeight: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 4 },
  footerAction: { fontSize: 14, fontWeight: "500" },
});
