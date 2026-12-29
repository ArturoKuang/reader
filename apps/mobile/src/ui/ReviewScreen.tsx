import { useCallback, useEffect, useMemo, useRef, useState, type ComponentRef } from "react";
import { ActivityIndicator, Keyboard, KeyboardAvoidingView, Platform, Pressable, ScrollView, StyleSheet, Text, TextInput, useWindowDimensions, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import {
  DAY_SECONDS,
  FSRS_GRADES,
  REVIEW_CONFIDENCE_OPTIONS,
  clozeMatches,
  deferToTomorrow,
  elapsedDays,
  intervalLabel,
  recallProbability,
  schedule,
  wordReviewCue,
  type FSRSCard,
  type FSRSGrade,
  type ReviewConfidence,
} from "../notebook/fsrs";
import {
  saveReviewIfCurrent,
  type DueReviewItem,
} from "../notebook/learningStore";
import { loadReviewListsForBooks, reviewSource } from "./loadReviewLists";
import { passageLocator } from "../shared/navigation";
import { useSync } from "./sync/SyncProvider";
import { useTheme } from "./ThemeProvider";
import type { JumpTo } from "./navigation";
import { ownWords } from "../shared/ownWords";
import { layout, PaperAction, PaperHeader, typeRamp } from "./Paper";
import { tokens } from "./tokens";

function formatDate(epochSeconds: number): string {
  return new Date(epochSeconds * 1_000).toLocaleDateString("en-US", {
    month: "short",
    day: "numeric",
  });
}

export function ReviewScreen({
  books,
  onBack,
  onOpenSource,
}: {
  books: readonly LibraryBook[];
  onBack: () => void;
  onOpenSource: (book: LibraryBook, jumpTo?: JumpTo) => void;
}) {
  const sync = useSync();
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const { width, height, fontScale } = useWindowDimensions();
  const scroll = useRef<ComponentRef<typeof ScrollView>>(null);
  const editor = useRef<ComponentRef<typeof TextInput>>(null);
  const [typing, setTyping] = useState(false);
  useEffect(() => {
    if (Platform.OS !== "ios") return;
    const listener = Keyboard.addListener("keyboardDidShow", () => {
      if (!editor.current?.isFocused()) return;
      setTyping(true);
      // The header can grow to two rows with larger text.
      scroll.current?.measureInWindow((_, top) => {
        const input = editor.current;
        if (input?.isFocused()) scroll.current?.scrollResponderScrollNativeHandleToKeyboard(input, top + 16, true);
      });
    });
    const hide = Keyboard.addListener("keyboardDidHide", () => setTyping(false));
    return () => { listener.remove(); hide.remove(); };
  }, []);
  const own = ownWords(palette.mode === "dark");
  const [phase, setPhase] = useState<"loading" | "ready" | "saving" | "saveFailed" | "loadFailed" | "changed">("loading");
  const saving = phase === "saving";
  const savingRef = useRef(false);
  const [due, setDue] = useState<DueReviewItem[]>([]);
  const [scheduled, setScheduled] = useState<DueReviewItem[]>([]);
  const [nowSeconds, setNowSeconds] = useState(() => Math.floor(Date.now() / 1_000));
  const [clozeInput, setClozeInput] = useState("");
  const [recallInput, setRecallInput] = useState("");
  const [confidence, setConfidence] = useState<ReviewConfidence>("");
  const [revealedKey, setRevealedKey] = useState<string | null>(null);
  const [timingOpen, setTimingOpen] = useState(false);
  const [recovery, setRecovery] = useState<{
    item: DueReviewItem;
    previous: FSRSCard;
    next: FSRSCard;
    wrongTyped?: string;
  } | null>(null);
  const [receipt, setReceipt] = useState<string | null>(null);

  const fetchLists = useCallback((timestampSeconds: number) =>
    loadReviewListsForBooks(books, sync, timestampSeconds), [books, sync]);

  useEffect(() => {
    // Refresh between cards. A changed shelf must not swap the question
    // out from under an answer or a confidence choice.
    if (phase !== "loading") return;
    let cancelled = false;
    const now = Date.now() / 1_000;
    void fetchLists(now).then((lists) => {
      if (cancelled) return;
      setNowSeconds(now);
      setDue(lists.due);
      setScheduled(lists.scheduled);
      setPhase("ready");
    }).catch(() => {
      if (!cancelled) setPhase("loadFailed");
    });
    return () => {
      cancelled = true;
    };
  }, [fetchLists, phase]);

  const current = (revealedKey && due.find((item) => item.key === revealedKey)) || due[0] || null;
  const revealed = !!current && current.key === revealedKey;
  const displayed = recovery?.item ?? current;
  const word = displayed?.word;
  const cue = useMemo(() => word && wordReviewCue(word), [word]);
  const question = typeof current?.note?.extras.question === "string" ? current.note.extras.question.trim() : "";
  const quote = current?.note?.quote.trim();
  const topic = cue?.prompt ? "A word in context" : cue ? "From your words" : "From your notes";
  const availableWidth = Math.min(layout.maxWidth, width - insets.left - insets.right);
  const wide = availableWidth / fontScale >= 340;
  // Allow 48 points for the inset and gaps, then at least 66 per grade.
  const fourAcross = (availableWidth - 48) / fontScale >= 266;
  // Android scales large fonts nonlinearly. A pair of grade buttons still
  // fits at 200% on a 320dp screen with the full interval underneath.
  const singleColumn = (availableWidth - 48) / fontScale < (Platform.OS === "android" ? 134 : 154);
  // Leave room to compare both answers in a short window.
  const pinGrades = !singleColumn && height - insets.top - insets.bottom >= (fourAcross ? 260 : 310) + fontScale * 125;
  const title = phase === "changed" ? "Review" : recovery ? "Recovery" : current ? "Review · " + due.length + " due" : "Review";
  const draft = recovery?.wrongTyped || clozeInput || recallInput;

  function reloadReview() {
    setClozeInput("");
    setRecallInput("");
    setConfidence("");
    setRevealedKey(null);
    setTimingOpen(false);
    setReceipt(null);
    setRecovery(null);
    setPhase("loading");
  }

  function reveal() {
    Keyboard.dismiss();
    if (current) setRevealedKey(current.key);
  }

  const saveChange = useCallback(async (item: DueReviewItem, next: FSRSCard, onSaved: () => void) => {
    if (savingRef.current || (phase !== "ready" && phase !== "saveFailed")) return;
    savingRef.current = true;
    setPhase("saving");
    try {
      const source = await reviewSource(item.book, sync);
      // During recovery the first grade has already been saved.
      const shown = recovery ? { ...item, card: recovery.next } : item;
      if (!await saveReviewIfCurrent(source, shown, next)) {
        setPhase("changed");
        return;
      }
      onSaved();
      setPhase("loading");
    } catch {
      setPhase("saveFailed");
    } finally {
      savingRef.current = false;
    }
  }, [phase, recovery, sync]);

  const applyGrade = useCallback((item: DueReviewItem, grade: FSRSGrade, wrongTyped?: string) => {
    const now = Date.now() / 1_000;
    Keyboard.dismiss();
    const prev = item.card;
    const next = schedule(prev, grade, now, confidence);
    void saveChange(item, next, () => {
      setClozeInput("");
      setRecallInput("");
      setConfidence("");
      setRevealedKey(null);
      setTimingOpen(false);
      if (next.retry) {
        setRecovery({ item, previous: prev, next, wrongTyped });
        setReceipt(null);
      } else {
        setRecovery(null);
        setReceipt(`${item.book.title} · ${FSRS_GRADES[grade - 1].label} · Returns ${formatDate(next.dueAt)}`);
      }
    });
  }, [confidence, saveChange]);

  function handleCheckCloze(item: DueReviewItem) {
    if (!item.word) return;
    const typed = clozeInput.trim();
    if (!typed || clozeMatches(typed, item.word.word) || item.card.retry) {
      reveal();
    } else {
      void applyGrade(item, 1, typed);
    }
  }

  function jumpToSource(item: DueReviewItem) {
    Keyboard.dismiss();
    const anchor = item.note ?? cue?.lookup;
    const locator = passageLocator(item.book.format, anchor?.page, anchor?.cfi);
    if (anchor?.id) onOpenSource(item.book, { highlightId: anchor.id, sourceOnly: true, ...(locator && { locator }) });
    else if (locator) onOpenSource(item.book, { locator });
    else onOpenSource(item.book);
  }

  function renderTiming(card: FSRSCard) {
    const r = recallProbability(elapsedDays(card, nowSeconds), card.stability);
    return (
      <View style={[styles.timingBox, { borderTopColor: palette.line }]}>
        <Pressable accessibilityRole="button" accessibilityState={{ expanded: timingOpen }} style={styles.textButton}
          onPress={() => setTimingOpen((open) => !open)}>
          <Text style={[styles.timingToggle, { color: palette.muted }]}>
            Review timing · FSRS-6 {timingOpen ? "▾" : "▸"}
          </Text>
        </Pressable>
        {timingOpen ? (
          <View style={styles.timingGrid}>
            <Text style={[styles.caption, { color: palette.muted }]}>Stability: {card.stability.toFixed(2)} days</Text>
            <Text style={[styles.caption, { color: palette.muted }]}>Difficulty: {card.difficulty.toFixed(2)} / 10</Text>
            <Text style={[styles.caption, { color: palette.muted }]}>Retrievability: {Math.round(r * 100)}%</Text>
            <Text style={[styles.caption, { color: palette.muted }]}>
              Due: {card.retry ? "End of session" : formatDate(card.dueAt)}
            </Text>
          </View>
        ) : null}
      </View>
    );
  }

  const inputStyle = [styles.input, { borderColor: palette.line, color: palette.ink, backgroundColor: palette.paper }];
  const primaryBtnStyle = [styles.primaryBtn, { backgroundColor: palette.ink }];
  const primaryBtnTextStyle = [styles.primaryBtnText, { color: palette.paper }];
  const secondaryBtnStyle = [styles.secondaryBtn, { borderColor: palette.line }];
  const secondaryBtnTextStyle = [styles.secondaryBtnText, { color: palette.ink }];
  const noteBoxStyle = [styles.noteBox, { color: own.ink, backgroundColor: own.fill }];
  const sourceLink = displayed && (
    <Pressable accessibilityRole="button" style={styles.textButton} onPress={() => jumpToSource(displayed)}>
      <Text style={[styles.link, { color: palette.accent }]}>{word && !cue?.lookup ? "Open book ↗" : "View source line ↗"}</Text>
    </Pressable>
  );
  const wordAnswer = word && cue && (recovery || revealed) ? (
    <View style={styles.block}>
      <Text testID="review-word-answer" accessibilityRole="header" style={[styles.heading, { color: palette.ink }]}>
        {word.word}
      </Text>
      {cue.prompt ? <Text style={[styles.prose, { color: palette.ink }]}>{cue.answer}</Text> : null}
      {cue.meaning ? (
        <View style={styles.answer}>
          <Text style={[styles.kicker, { color: palette.muted }]}>Your lookup</Text>
          <Text style={[styles.noteBox, { color: palette.ink, borderWidth: 1.5, borderColor: own.line }]}>{cue.meaning}</Text>
        </View>
      ) : null}
    </View>
  ) : null;

  const spoken = (text: string) => text.replace(/________/g, "blank");
  const placeholder = cue?.prompt ? "Type the missing word" : "Type the word";
  const wordPrompt = !current || !cue || wordAnswer ? null : !cue.canRecall ? (
    <View style={styles.block}>
      <Text style={[styles.bodyText, { color: palette.ink }]}>
        This word has no saved sentence or meaning to use as a clue.
      </Text>
      <Pressable accessibilityRole="button" testID="review-reveal" style={primaryBtnStyle} onPress={reveal}>
        <Text style={primaryBtnTextStyle}>Show word</Text>
      </Pressable>
    </View>
  ) : (
    <View style={styles.block}>
      <Text accessibilityLabel={cue.prompt ? spoken(cue.prompt) : undefined} style={[styles.prose, { color: palette.ink }]}>
        {cue.prompt ?? "Which word did you save for this meaning?"}
      </Text>
      {!cue.prompt && cue.hint ? (
        <Text accessibilityLabel={spoken(cue.hint)} style={[styles.bodyText, { color: palette.ink }]}>{cue.hint}</Text>
      ) : null}
      <TextInput
        testID="review-cloze-input"
        ref={editor}
        value={clozeInput}
        onChangeText={setClozeInput}
        onSubmitEditing={() => handleCheckCloze(current)}
        accessibilityLabel={placeholder}
        placeholder={placeholder}
        placeholderTextColor={palette.muted}
        autoCapitalize="none"
        autoCorrect={false}
        style={inputStyle}
      />
      {cue.prompt && cue.hint ? (
        <Text accessibilityLabel={"Your meaning: " + spoken(cue.hint)} style={[styles.caption, { color: palette.muted }]}>
          Your meaning: {cue.hint}
        </Text>
      ) : null}
      <View style={styles.actions}>
        <Pressable accessibilityRole="button"
          testID="review-check-word"
          style={primaryBtnStyle}
          onPress={() => handleCheckCloze(current)}
        >
          <Text style={primaryBtnTextStyle}>Check the word</Text>
        </Pressable>
        <Pressable accessibilityRole="button" style={secondaryBtnStyle} onPress={() => void applyGrade(current, 1)}>
          <Text style={secondaryBtnTextStyle}>I don&apos;t remember</Text>
        </Pressable>
      </View>
    </View>
  );

  const grades = current && revealed && !recovery && (saving || phase === "ready" || phase === "saveFailed") ? (
    <View testID="review-grades" style={styles.gradeSection}>
      <Text style={[styles.subheading, { color: palette.ink }]}>How did recall feel?</Text>
      <View style={styles.gradeGrid}>
        {FSRS_GRADES.map(({ grade, label }) => {
          const preview = schedule(current.card, grade, nowSeconds, confidence);
          const sub = preview.retry
            ? "This session"
            : preview.dueAt - preview.lastReviewedAt <= DAY_SECONDS
              ? "Tomorrow"
              : intervalLabel(preview);
          return (
            <Pressable
              key={grade}
              testID={`review-grade-${label.toLowerCase()}`}
              accessibilityRole="button"
              accessibilityLabel={label + ", " + sub}
              disabled={saving}
              style={({ pressed }) => [
                styles.gradeBtn,
                singleColumn && styles.stackedGrade,
                { flexBasis: fourAcross ? "22%" : singleColumn ? "100%" : "46%", borderColor: palette.line, backgroundColor: pressed ? palette.pill : palette.paper },
              ]}
              onPress={() => void applyGrade(current, grade)}
            >
              <Text style={[styles.gradeLabel, { color: palette.ink }]}>{label}</Text>
              <Text style={[styles.gradeHint, { color: palette.muted }]}>{sub}</Text>
            </Pressable>
          );
        })}
      </View>
    </View>
  ) : null;

  const trailing = typing ? (
    <PaperAction testID="review-dismiss-keyboard" label="Done" accessibilityLabel="Hide keyboard" onPress={Keyboard.dismiss} />
  ) : !pinGrades && grades ? (
    <PaperAction testID="review-show-grades" label="Grades" accessibilityLabel="Show grades"
      onPress={() => scroll.current?.scrollToEnd({ animated: false })} />
  ) : (
    <PaperAction label={singleColumn ? "Later" : "Finish later"} accessibilityLabel="Finish later" onPress={onBack} color={palette.muted} />
  );

  return (
    <KeyboardAvoidingView testID="review-screen" behavior="padding" keyboardVerticalOffset={insets.top}
      style={[styles.screen, { backgroundColor: palette.paper }]}>
      <PaperHeader title={singleColumn ? undefined : title}
        backTestID="review-back" onBack={onBack} trailing={phase === "changed" ? null : trailing} />
      {phase === "saveFailed" ? (
        <Text accessibilityRole="alert" style={[styles.feedback, { color: palette.statusError }]}>
          Couldn’t save this change. Please try again.
        </Text>
      ) : null}
      <ScrollView ref={scroll} testID="review-scroll" style={styles.screen}
        key={phase === "changed" ? "changed" : recovery ? "recovery" : (current?.key ?? "done") + String(revealed)}
        keyboardShouldPersistTaps="handled" keyboardDismissMode="on-drag"
        contentContainerStyle={[styles.content, { paddingBottom: pinGrades && grades ? 16 : insets.bottom + 20 }]}>
        {singleColumn ? <Text accessibilityRole="header" style={[styles.heading, { color: palette.ink }]}>{title}</Text> : null}
        {phase === "loading" ? <ActivityIndicator accessibilityLabel="Loading review" color={palette.muted} /> : phase === "loadFailed" ? (
          <View style={styles.card}>
            <Text accessibilityRole="alert" style={[styles.bodyText, { color: palette.statusError }]}>Couldn’t open your review.</Text>
            <Pressable accessibilityRole="button" style={primaryBtnStyle} onPress={() => setPhase("loading")}>
              <Text style={primaryBtnTextStyle}>Try again</Text>
            </Pressable>
          </View>
        ) : phase === "changed" ? (
          <View style={styles.card}>
            <Text accessibilityRole="alert" style={[styles.heading, { color: palette.ink }]}>This review changed</Text>
            <Text style={[styles.bodyText, { color: palette.inkSecondary }]}>
              Your grade wasn’t saved. Reload to see what’s due.
            </Text>
            <Pressable testID="review-reload" accessibilityRole="button" style={primaryBtnStyle} onPress={reloadReview}>
              <Text style={primaryBtnTextStyle}>Reload review</Text>
            </Pressable>
            {draft.trim() ? (
              <View style={styles.answer}>
                <Text style={[styles.kicker, { color: palette.muted }]}>Your answer</Text>
                <Text selectable style={[styles.bodyText, { color: palette.ink }]}>{draft}</Text>
              </View>
            ) : null}
          </View>
        ) : recovery ? (
          <View style={styles.card}>
            <Text style={[styles.kicker, { color: palette.muted }]}>Review · {recovery.item.book.title}</Text>
            <Text style={[styles.heading, { color: palette.ink }]}>
              {recovery.wrongTyped
                ? "A different word"
                : "A shorter interval"}
            </Text>
            <Text style={[styles.caption, { color: palette.muted }]}>
              Stability adjusts from {recovery.previous.stability.toFixed(2)} to{" "}
              {recovery.next.stability.toFixed(2)} days. This will come back once at the end of this session.
            </Text>
            {recovery.wrongTyped ? (
              <Text style={[styles.bodyText, { color: palette.ink }]}>You answered: {recovery.wrongTyped}</Text>
            ) : null}
            {wordAnswer ?? <Text style={noteBoxStyle}>{recovery.item.note?.body}</Text>}
            {sourceLink}
            <View style={styles.actions}>
              <Pressable accessibilityRole="button" style={primaryBtnStyle} disabled={saving} onPress={() => setRecovery(null)}>
                <Text style={primaryBtnTextStyle}>
                  {due.length > 1 ? "Continue" : "Try again"}
                </Text>
              </Pressable>
              <Pressable accessibilityRole="button"
                style={secondaryBtnStyle}
                disabled={saving}
                onPress={() => {
                  const deferred = deferToTomorrow(recovery.next, Date.now() / 1_000);
                  void saveChange(recovery.item, deferred, () => setRecovery(null));
                }}
              >
                <Text style={secondaryBtnTextStyle}>Leave for tomorrow</Text>
              </Pressable>
              {recovery.wrongTyped ? (
                <Pressable accessibilityRole="button"
                  testID="review-override-same"
                  disabled={saving}
                  style={secondaryBtnStyle}
                  onPress={() => {
                    const typed = recovery.wrongTyped ?? "";
                    void saveChange(recovery.item, recovery.previous, () => {
                      setRecovery(null);
                      setClozeInput(typed);
                      setRevealedKey(recovery.item.key);
                    });
                  }}
                >
                  <Text style={secondaryBtnTextStyle}>I meant the same thing</Text>
                </Pressable>
              ) : null}
            </View>
            {renderTiming(recovery.next)}
          </View>
        ) : !current ? (
          <View style={styles.card}>
            <Text style={[styles.heading, { color: palette.ink }]}>Nothing else due today</Text>
            {scheduled.map((item) => (
              <View key={item.key} style={[styles.scheduledRow, { borderBottomColor: palette.line }]}>
                <Text style={[styles.bodyText, { color: palette.ink }]} numberOfLines={1}>
                  {item.word?.word ?? item.note?.body ?? ""}
                </Text>
                <Text style={[styles.caption, { color: palette.muted }]}>
                  {item.card.lastGrade ? FSRS_GRADES[item.card.lastGrade - 1].label : "Scheduled"} · Returns{" "}
                  {formatDate(item.card.dueAt)}
                </Text>
              </View>
            ))}
            <Pressable accessibilityRole="button" style={primaryBtnStyle} onPress={onBack}>
              <Text style={primaryBtnTextStyle}>Back to Library</Text>
            </Pressable>
          </View>
        ) : (
          <View style={styles.card}>
            <View style={styles.context}>
              <Text style={[styles.kicker, { color: palette.inkSecondary }]}>
                {current.card.retry ? "Back to this one" : topic}
              </Text>
              <Text style={[typeRamp.meta, styles.source, { color: palette.muted }]}>{current.book.title}</Text>
            </View>
            {cue ? (
              wordAnswer ?? wordPrompt
            ) : (
              <View style={styles.block}>
                {revealed ? (
                  <View style={styles.block}>
                    {recallInput.trim() ? (
                      <View style={styles.answer}>
                        <Text style={[styles.kicker, { color: palette.muted }]}>You recalled</Text>
                        <Text selectable style={[styles.bodyText, { color: palette.ink }]}>{recallInput}</Text>
                      </View>
                    ) : null}
                    <View style={styles.answer}>
                      <Text style={[styles.kicker, { color: palette.muted }]}>Your original note</Text>
                      <Text selectable style={noteBoxStyle}>{current.note?.body ?? ""}</Text>
                    </View>
                    {confidence ? (
                      <Text style={[styles.caption, { color: palette.muted }]}>You chose “{confidence}” before looking.</Text>
                    ) : null}
                    {question || quote ? (
                      <Text style={[question ? styles.bodyText : styles.prose, { color: palette.inkSecondary }]}>
                        {question || "“" + quote + "”"}
                      </Text>
                    ) : null}
                  </View>
                ) : (
                  <View style={styles.block}>
                    <Text accessibilityRole="header" style={[styles.prompt, { color: palette.ink }]}>
                      {question || (quote ? "What did you write about this line?" : "What do you remember about this note?")}
                    </Text>
                    {!question && quote ? (
                      <Text style={[styles.prose, { color: palette.ink }]}>“{quote}”</Text>
                    ) : null}
                    <TextInput
                      testID="review-recall-input"
                      ref={editor}
                      value={recallInput}
                      onChangeText={setRecallInput}
                      accessibilityLabel="Your recall"
                      placeholder="Think it through or write a few words…"
                      placeholderTextColor={palette.muted}
                      multiline
                      style={[inputStyle, styles.multiline, { maxHeight: Math.max(88, Math.min(220, height * 0.31)) }]}
                    />
                    <View style={styles.confidenceRow}>
                      <Text style={[styles.caption, { color: palette.muted }, !wide && styles.full]}>How sure?</Text>
                      {REVIEW_CONFIDENCE_OPTIONS.map((level) => {
                        const selected = confidence === level;
                        return (
                          <Pressable
                            key={level}
                            testID={`review-confidence-${level.toLowerCase()}`}
                            accessibilityRole="button"
                            accessibilityState={{ selected }}
                            style={[
                              styles.chip,
                              singleColumn && styles.stackedChip,
                              { borderColor: selected ? palette.ink : palette.line },
                              selected ? { backgroundColor: palette.pill } : null,
                            ]}
                            onPress={() => {
                              Keyboard.dismiss();
                              setConfidence(selected ? "" : level);
                            }}
                          >
                            <Text style={[styles.chipLabel, { color: palette.ink }, selected ? styles.chipLabelOn : null]}>
                              {level}
                            </Text>
                          </Pressable>
                        );
                      })}
                    </View>
                    <View style={styles.actions}>
                      <Pressable accessibilityRole="button"
                        testID="review-reveal"
                        style={primaryBtnStyle}
                        onPress={reveal}
                      >
                        <Text style={primaryBtnTextStyle}>Reveal note</Text>
                      </Pressable>
                      <Pressable accessibilityRole="button" style={secondaryBtnStyle} onPress={() => void applyGrade(current, 1)}>
                        <Text style={secondaryBtnTextStyle}>Forgot</Text>
                      </Pressable>
                    </View>
                  </View>
                )}
              </View>
            )}

            <View style={styles.controls}>
              {sourceLink}
              {renderTiming(current.card)}
            </View>
          </View>
        )}
        {receipt && !revealed ? <Text style={[styles.receipt, { color: palette.muted }]}>{receipt}</Text> : null}
        {!pinGrades && grades}
      </ScrollView>
      {pinGrades && grades ? (
        <View style={[styles.footer, { borderTopColor: palette.line, backgroundColor: palette.paper, paddingBottom: Math.max(insets.bottom, 12) }]}>
          {grades}
        </View>
      ) : null}
    </KeyboardAvoidingView>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  content: { padding: 20, gap: 12, maxWidth: layout.maxWidth, width: "100%", alignSelf: "center" },
  footer: { borderTopWidth: layout.hairline, paddingHorizontal: 14, paddingTop: 12 },
  gradeSection: { alignSelf: "center", width: "100%", maxWidth: layout.maxWidth, gap: 8 },
  gradeHint: { fontSize: 12, textAlign: "center" },
  textButton: { minHeight: layout.target, justifyContent: "center", alignSelf: "flex-start" },
  full: { width: "100%" },
  prompt: typeRamp.title,
  card: { gap: 12 },
  kicker: typeRamp.kicker,
  context: { flexDirection: "row", alignItems: "baseline", columnGap: 12, rowGap: 3, flexWrap: "wrap" },
  source: { flexShrink: 1 },
  controls: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", flexWrap: "wrap", columnGap: 12 },
  answer: { gap: 4 },
  heading: typeRamp.heading,
  subheading: typeRamp.label,
  prose: typeRamp.passage,
  bodyText: typeRamp.body,
  noteBox: {
    ...typeRamp.body,
    borderRadius: 8,
    padding: 12,
  },
  block: { gap: 10 },
  input: {
    borderWidth: 1,
    borderRadius: 8,
    paddingHorizontal: 12,
    paddingVertical: 10,
    fontSize: 15,
  },
  multiline: { minHeight: 88, textAlignVertical: "top" },
  confidenceRow: { flexDirection: "row", alignItems: "center", gap: 8, flexWrap: "wrap" },
  chip: {
    minHeight: layout.target,
    alignItems: "center",
    justifyContent: "center",
    flex: 1,
    borderWidth: 1,
    borderRadius: tokens.radius.chip,
    paddingHorizontal: 3,
    paddingVertical: 6,
  },
  chipLabel: { fontSize: 14, textAlign: "center" },
  stackedChip: { flexBasis: "100%" },
  chipLabelOn: { fontWeight: "600" },
  actions: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
  primaryBtn: {
    minHeight: layout.target,
    justifyContent: "center",
    borderRadius: 8,
    paddingHorizontal: 14,
    paddingVertical: 10,
  },
  primaryBtnText: { fontSize: 14, fontWeight: "600" },
  secondaryBtn: {
    minHeight: layout.target,
    justifyContent: "center",
    borderWidth: 1,
    borderRadius: 8,
    paddingHorizontal: 14,
    paddingVertical: 10,
  },
  secondaryBtnText: { fontSize: 14 },
  gradeGrid: { flexDirection: "row", flexWrap: "wrap", gap: 6 },
  gradeBtn: {
    flexGrow: 1,
    justifyContent: "center",
    minHeight: 56,
    alignItems: "center",
    borderWidth: 1,
    borderRadius: 8,
    paddingVertical: 10,
    paddingHorizontal: 3,
    gap: 2,
  },
  stackedGrade: { paddingVertical: 4 },
  gradeLabel: { ...typeRamp.label, textAlign: "center" },
  caption: { fontSize: 12 },
  link: typeRamp.label,
  timingBox: { gap: 6 },
  timingToggle: typeRamp.kicker,
  timingGrid: { gap: 2 },
  scheduledRow: { paddingVertical: 6, borderBottomWidth: 1, gap: 2 },
  receipt: { fontSize: 12, textAlign: "center" },
  feedback: { ...typeRamp.meta, textAlign: "center", paddingHorizontal: 16, paddingVertical: 6 },
});
