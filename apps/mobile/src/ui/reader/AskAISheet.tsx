import { useState } from "react";
import {
  ActivityIndicator,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  ScrollView,
  Share,
  StyleSheet,
  Text,
  TextInput,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { ASK_QUICK_ACTIONS, type AskTurn } from "../../shared/aiPrompts";
import type { AIProviderId } from "../../shared/settings";
import { useTheme } from "../ThemeProvider";
import { tokens } from "../tokens";

export type AskAIViewState =
  | { status: "unconfigured" }
  | { status: "idle" }
  | { status: "asking"; question: string }
  | { status: "error"; message: string; lastQuestion: string };

/**
 * Quiet Editorial Utility ("Editorial Margin Scholar") Ask AI sheet for mobile.
 * Flat typographic marginalia separated by 1px hairlines and 2px left margin rules —
 * zero chat bubbles, zero sparkle motifs, zero nested cards.
 */
export function AskAISheet({
  state,
  provider,
  configuredProviders,
  modelLabel,
  focusQuote,
  locationLabel,
  turns,
  initialPrompt,
  onSelectProvider,
  onUnpinFocus,
  onAsk,
  onStop,
  onClear,
  onSaveAsNote,
  onOpenSettings,
  onClose,
}: {
  state: AskAIViewState;
  provider: AIProviderId;
  configuredProviders: Record<AIProviderId, boolean>;
  modelLabel: string;
  focusQuote?: string;
  locationLabel: string;
  turns: readonly AskTurn[];
  initialPrompt?: string;
  onSelectProvider: (provider: AIProviderId) => void;
  onUnpinFocus: () => void;
  onAsk: (question: string) => void;
  onStop: () => void;
  onClear: () => void;
  onSaveAsNote: (turn: AskTurn) => void;
  onOpenSettings: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const [question, setQuestion] = useState(initialPrompt ?? "");
  const isAsking = state.status === "asking";

  function submit(text?: string) {
    const prompt = (text ?? question).trim();
    if (!prompt || isAsking) return;
    setQuestion("");
    onAsk(prompt);
  }

  return (
    <KeyboardAvoidingView
      style={styles.overlay}
      behavior={Platform.OS === "ios" ? "padding" : undefined}
      pointerEvents="box-none"
    >
      <Pressable
        testID="ask-ai-backdrop"
        accessibilityLabel="Dismiss Ask AI"
        onPress={onClose}
        style={[styles.backdrop, { backgroundColor: palette.backdrop }]}
      />
      <View
        testID="ask-ai-sheet"
        style={[
          styles.sheet,
          { backgroundColor: palette.paper, borderTopColor: palette.line, paddingBottom: Math.max(insets.bottom, 12) },
        ]}
      >
        <View style={[styles.handle, { backgroundColor: palette.line }]} />

        {/* Top Bar: Title + Provider Switcher + Clear + Close */}
        <View style={[styles.header, { borderBottomColor: palette.line }]}>
          <View style={styles.titleBlock}>
            <Text style={[styles.title, { color: palette.ink }]}>Ask AI</Text>
            <Text style={[styles.modelCaption, { color: palette.inkSecondary }]} numberOfLines={1}>
              {modelLabel}
            </Text>
          </View>
          <View style={styles.providerRow}>
            {(["openai", "anthropic"] as const).map((id) => {
              const active = provider === id;
              const ready = configuredProviders[id];
              return (
                <Pressable
                  key={id}
                  testID={`ask-ai-provider-${id}`}
                  accessibilityRole="button"
                  accessibilityState={{ selected: active }}
                  onPress={() => onSelectProvider(id)}
                  style={[
                    styles.providerChip,
                    {
                      backgroundColor: active ? palette.ink : palette.subtle,
                      borderColor: active ? palette.ink : palette.line,
                      opacity: ready || active ? 1 : 0.6,
                    },
                  ]}
                >
                  <Text style={[styles.providerLabel, { color: active ? palette.paper : palette.ink }]}>
                    {id === "openai" ? "OpenAI" : "Claude"}
                  </Text>
                </Pressable>
              );
            })}
            {turns.length > 0 ? (
              <Pressable
                testID="ask-ai-clear"
                accessibilityRole="button"
                accessibilityLabel="Clear conversation"
                onPress={onClear}
                style={styles.headerBtn}
              >
                <Text style={[styles.clearText, { color: palette.inkSecondary }]}>Clear</Text>
              </Pressable>
            ) : null}
            <Pressable
              testID="ask-ai-close"
              accessibilityRole="button"
              accessibilityLabel="Close Ask AI"
              onPress={onClose}
              style={styles.headerBtn}
            >
              <Text style={[styles.closeText, { color: palette.inkSecondary }]}>✕</Text>
            </Pressable>
          </View>
        </View>

        {/* Passage Focus Strip */}
        <View style={[styles.focusBar, { borderBottomColor: palette.line }]}>
          {focusQuote ? (
            <View style={styles.focusRow}>
              <View style={[styles.focusRule, { backgroundColor: palette.ruleAccent }]} />
              <Text style={[styles.focusQuote, { color: palette.inkSecondary }]} numberOfLines={2}>
                “{focusQuote}”{locationLabel ? ` · ${locationLabel}` : ""}
              </Text>
              <Pressable
                testID="ask-ai-unpin"
                accessibilityRole="button"
                accessibilityLabel="Ask about whole book instead"
                onPress={onUnpinFocus}
                style={styles.unpinBtn}
              >
                <Text style={[styles.unpinLabel, { color: palette.inkSecondary }]}>Clear focus</Text>
              </Pressable>
            </View>
          ) : (
            <Text style={[styles.metaLine, { color: palette.inkSecondary }]} numberOfLines={1}>
              Whole book · {locationLabel || "Current location"}
            </Text>
          )}
        </View>

        {/* Quick Actions Strip */}
        {state.status !== "unconfigured" ? (
          <ScrollView
            horizontal
            showsHorizontalScrollIndicator={false}
            contentContainerStyle={styles.quickStrip}
            style={[styles.quickScroll, { borderBottomColor: palette.line }]}
          >
            {ASK_QUICK_ACTIONS.map((action) => (
              <Pressable
                key={action.id}
                testID={`ask-ai-quick-${action.id}`}
                accessibilityRole="button"
                disabled={isAsking}
                onPress={() => submit(action.prompt(!!focusQuote))}
                style={[styles.quickChip, { borderColor: palette.line, backgroundColor: palette.canvas }]}
              >
                <Text style={[styles.quickLabel, { color: palette.ink }]}>{action.label}</Text>
              </Pressable>
            ))}
          </ScrollView>
        ) : null}

        {/* Marginalia Stream */}
        <ScrollView style={styles.stream} contentContainerStyle={styles.streamContent} keyboardShouldPersistTaps="handled">
          {state.status === "unconfigured" ? (
            <View testID="ask-ai-unconfigured" style={styles.emptyBox}>
              <Text style={[styles.emptyTitle, { color: palette.ink }]}>Connect an AI provider</Text>
              <Text style={[styles.emptyBody, { color: palette.inkSecondary }]}>
                Add an OpenAI or Anthropic API key in Settings to ask grounded questions about this book. Keys stay in
                this device’s secure keychain.
              </Text>
              <Pressable
                testID="ask-ai-open-settings"
                accessibilityRole="button"
                onPress={onOpenSettings}
                style={[styles.settingsCta, { backgroundColor: palette.accent }]}
              >
                <Text style={[styles.settingsCtaLabel, { color: palette.accentInk }]}>Open AI Settings</Text>
              </Pressable>
            </View>
          ) : turns.length === 0 && !isAsking && state.status !== "error" ? (
            <View style={styles.emptyBox}>
              <Text style={[styles.emptyBody, { color: palette.inkSecondary }]}>
                Ask a question below or pick a quick prompt above. Answers cite pages and sections from this book.
              </Text>
            </View>
          ) : null}

          {turns.map((turn) => (
            <View key={turn.id} style={[styles.turnBlock, { borderBottomColor: palette.line }]}>
              <View style={styles.ruleRow}>
                <View style={[styles.rule, { backgroundColor: palette.ruleUser }]} />
                <Text style={[styles.questionText, { color: palette.ink }]}>{turn.question}</Text>
              </View>
              <View style={styles.ruleRow}>
                <View style={[styles.rule, { backgroundColor: palette.ruleAccent }]} />
                <View style={styles.answerBody}>
                  <Text style={[styles.answerText, { color: palette.ink }]}>{turn.answer}</Text>
                  <Text style={[styles.attribution, { color: palette.muted }]}>
                    {turn.provider === "anthropic" ? "Claude" : "OpenAI"} · {turn.model}
                    {turn.contextNote ? ` · ${turn.contextNote}` : ""}
                  </Text>
                  <View style={styles.turnActions}>
                    <Pressable
                      testID={`ask-ai-save-note-${turn.id}`}
                      accessibilityRole="button"
                      disabled={!!turn.savedNoteId}
                      onPress={() => onSaveAsNote(turn)}
                      style={styles.turnActionBtn}
                    >
                      <Text
                        style={[
                          styles.turnActionLabel,
                          { color: turn.savedNoteId ? palette.statusReady : palette.accent },
                        ]}
                      >
                        {turn.savedNoteId ? "Saved to notes ✓" : "Save as note"}
                      </Text>
                    </Pressable>
                    <Pressable
                      testID={`ask-ai-share-${turn.id}`}
                      accessibilityRole="button"
                      onPress={() => void Share.share({ message: turn.answer })}
                      style={styles.turnActionBtn}
                    >
                      <Text style={[styles.turnActionLabel, { color: palette.inkSecondary }]}>Share</Text>
                    </Pressable>
                  </View>
                </View>
              </View>
            </View>
          ))}

          {isAsking ? (
            <View testID="ask-ai-loading" style={styles.askingRow}>
              <ActivityIndicator size="small" color={palette.accent} />
              <Text style={[styles.metaLine, { color: palette.inkSecondary }]}>Reading book context…</Text>
            </View>
          ) : null}

          {state.status === "error" ? (
            <View testID="ask-ai-error" style={styles.errorBlock}>
              <Text style={[styles.errorText, { color: palette.statusError }]}>{state.message}</Text>
              <Pressable
                testID="ask-ai-retry"
                accessibilityRole="button"
                onPress={() => submit(state.lastQuestion)}
                style={styles.turnActionBtn}
              >
                <Text style={[styles.turnActionLabel, { color: palette.accent }]}>Retry</Text>
              </Pressable>
            </View>
          ) : null}
        </ScrollView>

        {/* Composer */}
        {state.status !== "unconfigured" ? (
          <View style={[styles.composer, { borderTopColor: palette.line }]}>
            <TextInput
              testID="ask-ai-input"
              accessibilityLabel="Ask about this book"
              multiline
              placeholder={focusQuote ? "Ask about this passage…" : "Ask about this book…"}
              placeholderTextColor={palette.muted}
              value={question}
              onChangeText={setQuestion}
              style={[styles.input, { backgroundColor: palette.subtle, color: palette.ink }]}
            />
            {isAsking ? (
              <Pressable
                testID="ask-ai-stop"
                accessibilityRole="button"
                accessibilityLabel="Stop generating"
                onPress={onStop}
                style={[styles.sendBtn, { backgroundColor: palette.statusError }]}
              >
                <Text style={[styles.sendLabel, { color: "#FFFFFF" }]}>Stop</Text>
              </Pressable>
            ) : (
              <Pressable
                testID="ask-ai-send"
                accessibilityRole="button"
                accessibilityLabel="Send question"
                disabled={!question.trim()}
                onPress={() => submit()}
                style={[
                  styles.sendBtn,
                  { backgroundColor: palette.accent, opacity: question.trim() ? 1 : 0.4 },
                ]}
              >
                <Text style={[styles.sendLabel, { color: palette.accentInk }]}>Ask</Text>
              </Pressable>
            )}
          </View>
        ) : null}
      </View>
    </KeyboardAvoidingView>
  );
}

const styles = StyleSheet.create({
  overlay: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0, justifyContent: "flex-end", zIndex: 25 },
  backdrop: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0 },
  sheet: {
    borderTopLeftRadius: tokens.radius.sheet,
    borderTopRightRadius: tokens.radius.sheet,
    borderTopWidth: 1,
    paddingTop: 10,
    maxHeight: "88%",
  },
  handle: { width: 36, height: 4, borderRadius: 2, alignSelf: "center", marginBottom: 8 },
  header: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    paddingHorizontal: 14,
    paddingBottom: 10,
    borderBottomWidth: 1,
    gap: 8,
  },
  titleBlock: { flex: 1, minWidth: 0 },
  title: { fontSize: tokens.type.heading.size, fontWeight: tokens.type.heading.weight },
  modelCaption: { fontSize: 12 },
  providerRow: { flexDirection: "row", alignItems: "center", gap: 6 },
  providerChip: {
    minHeight: 34,
    paddingHorizontal: 10,
    borderRadius: tokens.radius.chip,
    borderWidth: 1,
    alignItems: "center",
    justifyContent: "center",
  },
  providerLabel: { fontSize: 12, fontWeight: "600" },
  headerBtn: { minWidth: 36, minHeight: tokens.touchTarget, alignItems: "center", justifyContent: "center", paddingHorizontal: 4 },
  clearText: { fontSize: 13, fontWeight: "500" },
  closeText: { fontSize: 17 },
  focusBar: { paddingHorizontal: 14, paddingVertical: 8, borderBottomWidth: 1 },
  focusRow: { flexDirection: "row", alignItems: "center", gap: 8 },
  focusRule: { width: 2, alignSelf: "stretch", borderRadius: 1 },
  focusQuote: { flex: 1, fontFamily: "serif", fontStyle: "italic", fontSize: 13, lineHeight: 19 },
  unpinBtn: { minHeight: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 4 },
  unpinLabel: { fontSize: 12, fontWeight: "600" },
  metaLine: { fontSize: 13 },
  quickScroll: { maxHeight: 54, borderBottomWidth: 1 },
  quickStrip: { flexDirection: "row", alignItems: "center", gap: 8, paddingHorizontal: 14, paddingVertical: 8 },
  quickChip: {
    minHeight: 34,
    paddingHorizontal: 12,
    borderRadius: tokens.radius.chip,
    borderWidth: 1,
    justifyContent: "center",
  },
  quickLabel: { fontSize: 13, fontWeight: "500" },
  stream: { maxHeight: 380 },
  streamContent: { paddingBottom: 12 },
  emptyBox: { padding: 18, gap: 10 },
  emptyTitle: { fontSize: 16, fontWeight: "600" },
  emptyBody: { fontSize: 14, lineHeight: 21 },
  settingsCta: {
    alignSelf: "flex-start",
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    paddingHorizontal: 16,
    justifyContent: "center",
    marginTop: 4,
  },
  settingsCtaLabel: { fontSize: 15, fontWeight: "600" },
  turnBlock: { paddingHorizontal: 14, paddingVertical: 14, gap: 12, borderBottomWidth: 1 },
  ruleRow: { flexDirection: "row", gap: 10 },
  rule: { width: 2, borderRadius: 1 },
  questionText: { flex: 1, fontSize: 14, fontWeight: "600", lineHeight: 20 },
  answerBody: { flex: 1, gap: 8 },
  answerText: { fontFamily: "serif", fontSize: 15, lineHeight: 23 },
  attribution: { fontSize: 12 },
  turnActions: { flexDirection: "row", gap: 16 },
  turnActionBtn: { minHeight: 36, justifyContent: "center" },
  turnActionLabel: { fontSize: 13, fontWeight: "600" },
  askingRow: { flexDirection: "row", alignItems: "center", gap: 10, padding: 14 },
  errorBlock: { padding: 14, gap: 6 },
  errorText: { fontSize: 14, lineHeight: 20 },
  composer: {
    flexDirection: "row",
    alignItems: "flex-end",
    gap: 8,
    paddingHorizontal: 14,
    paddingTop: 10,
    borderTopWidth: 1,
  },
  input: {
    flex: 1,
    minHeight: tokens.touchTarget,
    maxHeight: 110,
    borderRadius: 10,
    paddingHorizontal: 12,
    paddingVertical: 10,
    fontSize: 16,
  },
  sendBtn: {
    minHeight: tokens.touchTarget,
    minWidth: 64,
    borderRadius: 10,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 14,
  },
  sendLabel: { fontSize: 15, fontWeight: "600" },
});
