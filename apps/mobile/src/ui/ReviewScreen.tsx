import { useCallback, useEffect, useState } from "react";
import { Pressable, ScrollView, StyleSheet, Text, TextInput, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import {
  DAY_SECONDS,
  FSRS_GRADES,
  REVIEW_CONFIDENCE_OPTIONS,
  clozeMatches,
  clozeSentence,
  deferToTomorrow,
  elapsedDays,
  intervalLabel,
  recallProbability,
  schedule,
  type FSRSCard,
  type FSRSGrade,
  type ReviewConfidence,
} from "../notebook/fsrs";
import {
  buildReviewLists,
  updateReviewCard,
  type BookReviewSource,
  type DueReviewItem,
} from "../notebook/learningStore";
import { readShelf } from "../reader/shelfWrites";
import { wordFromPayload } from "../sync/payload";
import type { JsonObject } from "../sync/wire";
import { useSync } from "./sync/SyncProvider";
import { useTheme } from "./ThemeProvider";
import type { JumpTo } from "./navigation";
import { tokens } from "./tokens";

function formatDate(epochSeconds: number): string {
  return new Date(epochSeconds * 1_000).toLocaleDateString("en-US", {
    month: "short",
    day: "numeric",
  });
}

function wordsForRecords(
  records: readonly { kind: string; id: string; deleted: boolean; payload: JsonObject }[],
): WordRecord[] {
  const words = new Map<string, WordRecord>();
  for (const record of records) {
    if (record.kind !== "word" || record.deleted) continue;
    const word = wordFromPayload(record.id, record.payload);
    if (word) words.set(word.id, word);
  }
  return [...words.values()];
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
  const [due, setDue] = useState<DueReviewItem[]>([]);
  const [scheduled, setScheduled] = useState<DueReviewItem[]>([]);
  const [nowSeconds, setNowSeconds] = useState(() => Math.floor(Date.now() / 1_000));
  const [clozeInput, setClozeInput] = useState("");
  const [recallInput, setRecallInput] = useState("");
  const [confidence, setConfidence] = useState<ReviewConfidence>("");
  const [revealed, setRevealed] = useState(false);
  const [timingOpen, setTimingOpen] = useState(false);
  const [recovery, setRecovery] = useState<{
    item: DueReviewItem;
    previous: FSRSCard;
    next: FSRSCard;
    wrongTyped?: string;
  } | null>(null);
  const [receipt, setReceipt] = useState<string | null>(null);

  const fetchLists = useCallback(async (timestampSeconds: number) => {
    const sources: BookReviewSource[] = [];
    for (const book of books) {
      const shelf = await readShelf(book.fingerprint);
      const merged = sync ? sync.mergeShelf(shelf, book.fingerprint) : shelf;
      const records = sync?.recordsFor(book.fingerprint) ?? [];
      sources.push({
        book,
        notes: merged.notes,
        words: wordsForRecords(records),
      });
    }
    return buildReviewLists(sources, timestampSeconds);
  }, [books, sync]);

  const reload = useCallback(async () => {
    const now = Date.now() / 1_000;
    const lists = await fetchLists(now);
    setNowSeconds(now);
    setDue(lists.due);
    setScheduled(lists.scheduled);
  }, [fetchLists]);

  useEffect(() => {
    let cancelled = false;
    const now = Date.now() / 1_000;
    void fetchLists(now).then((lists) => {
      if (cancelled) return;
      setNowSeconds(now);
      setDue(lists.due);
      setScheduled(lists.scheduled);
    });
    return () => {
      cancelled = true;
    };
  }, [fetchLists]);

  const current = due[0] ?? null;

  async function applyGrade(item: DueReviewItem, grade: FSRSGrade, wrongTyped?: string) {
    const now = Date.now() / 1_000;
    const prev = item.card;
    const next = schedule(prev, grade, now, confidence);
    await updateReviewCard(item.book.fingerprint, next);
    setClozeInput("");
    setRecallInput("");
    setConfidence("");
    setRevealed(false);
    setTimingOpen(false);
    if (next.retry) {
      setRecovery({ item, previous: prev, next, wrongTyped });
      setReceipt(null);
    } else {
      setRecovery(null);
      setReceipt(`${item.book.title} · ${FSRS_GRADES[grade - 1].label} · Returns ${formatDate(next.dueAt)}`);
    }
    await reload();
  }

  function handleCheckCloze(item: DueReviewItem) {
    if (!item.word) return;
    const typed = clozeInput.trim();
    if (!typed) {
      setRevealed(true);
      return;
    }
    if (clozeMatches(typed, item.word.word) || item.card.retry) {
      setRevealed(true);
    } else {
      void applyGrade(item, 1, typed);
    }
  }

  function jumpToSource(item: DueReviewItem) {
    const page = item.note?.page ?? item.word?.lookups[0]?.page;
    const locator =
      item.book.format === "pdf" && typeof page === "number" && page > 0
        ? ({ format: "pdf", page } as const)
        : undefined;
    const highlightId = item.note?.id;
    if (highlightId && locator) onOpenSource(item.book, { highlightId, locator });
    else if (highlightId) onOpenSource(item.book, { highlightId });
    else if (locator) onOpenSource(item.book, { locator });
    else onOpenSource(item.book);
  }

  function renderTiming(card: FSRSCard) {
    const r = recallProbability(elapsedDays(card, nowSeconds), card.stability);
    return (
      <View style={[styles.timingBox, { borderTopColor: palette.line }]}>
        <Pressable onPress={() => setTimingOpen((open) => !open)}>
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

  const cardStyle = [styles.card, { backgroundColor: palette.paper, borderColor: palette.line }];
  const inputStyle = [styles.input, { borderColor: palette.line, color: palette.ink, backgroundColor: palette.paper }];
  const primaryBtnStyle = [styles.primaryBtn, { backgroundColor: palette.ink }];
  const primaryBtnTextStyle = [styles.primaryBtnText, { color: palette.paper }];
  const secondaryBtnStyle = [styles.secondaryBtn, { borderColor: palette.line }];
  const secondaryBtnTextStyle = [styles.secondaryBtnText, { color: palette.ink }];
  const noteBoxStyle = [styles.noteBox, { color: palette.ink, backgroundColor: palette.canvas }];

  return (
    <View style={[styles.screen, { backgroundColor: palette.canvas, paddingBottom: Math.max(insets.bottom, 16) }]} testID="review-screen">
      <View style={[styles.header, { borderBottomColor: palette.line }]}>
        <Pressable testID="review-back" onPress={onBack} style={styles.back} accessibilityLabel="Back">
          <Text style={[styles.backLabel, { color: palette.muted }]}>‹</Text>
        </Pressable>
        <Text style={[styles.headerTitle, { color: palette.ink }]}>
          {recovery ? "Recovery" : current ? `Review · ${due.length} due` : "Review"}
        </Text>
        <Pressable onPress={onBack}>
          <Text style={[styles.captionLink, { color: palette.muted }]}>Finish later</Text>
        </Pressable>
      </View>
      <ScrollView contentContainerStyle={styles.content}>
        {recovery ? (
          <View style={cardStyle}>
            <Text style={[styles.kicker, { color: palette.muted }]}>Review · {recovery.item.book.title}</Text>
            <Text style={[styles.heading, { color: palette.ink }]}>
              {recovery.wrongTyped
                ? "Your answer and your note say different things"
                : "A shorter interval"}
            </Text>
            <Text style={[styles.caption, { color: palette.muted }]}>
              Stability adjusts from {recovery.previous.stability.toFixed(2)} to{" "}
              {recovery.next.stability.toFixed(2)} days. This will come back once at the end of this session.
            </Text>
            {recovery.wrongTyped ? (
              <Text style={[styles.bodyText, { color: palette.ink }]}>You answered: {recovery.wrongTyped}</Text>
            ) : null}
            <Text style={noteBoxStyle}>
              {recovery.item.word?.definition ?? recovery.item.note?.body ?? ""}
            </Text>
            <Pressable onPress={() => jumpToSource(recovery.item)}>
              <Text style={[styles.link, { color: palette.accent }]}>View source line ↗</Text>
            </Pressable>
            <View style={styles.actions}>
              <Pressable style={primaryBtnStyle} onPress={() => setRecovery(null)}>
                <Text style={primaryBtnTextStyle}>
                  {due.length > 1 ? "Continue" : "Try again"}
                </Text>
              </Pressable>
              <Pressable
                style={secondaryBtnStyle}
                onPress={() => {
                  const deferred = deferToTomorrow(recovery.next, Date.now() / 1_000);
                  void updateReviewCard(recovery.item.book.fingerprint, deferred).then(async () => {
                    setRecovery(null);
                    await reload();
                  });
                }}
              >
                <Text style={secondaryBtnTextStyle}>Leave for tomorrow</Text>
              </Pressable>
              {recovery.wrongTyped ? (
                <Pressable
                  testID="review-override-same"
                  style={secondaryBtnStyle}
                  onPress={() => {
                    const typed = recovery.wrongTyped ?? "";
                    void updateReviewCard(recovery.item.book.fingerprint, recovery.previous).then(async () => {
                      setRecovery(null);
                      setClozeInput(typed);
                      setRevealed(true);
                      await reload();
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
          <View style={cardStyle}>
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
            <Pressable style={primaryBtnStyle} onPress={onBack}>
              <Text style={primaryBtnTextStyle}>Back to Library</Text>
            </Pressable>
          </View>
        ) : (
          <View style={cardStyle}>
            <Text style={[styles.kicker, { color: palette.muted }]}>
              {current.book.title} · {current.word ? "Word" : "Note"}
            </Text>
            <Text style={[styles.heading, { color: palette.ink }]}>
              {current.card.retry
                ? "Back to this one"
                : current.word
                  ? "A word in context"
                  : "From your notes"}
            </Text>
            {current.word ? (
              revealed ? (
                <View style={styles.block}>
                  <Text style={[styles.prose, { color: palette.ink }]}>
                    {current.word.lookups[0]?.sentence ?? current.word.word}
                  </Text>
                  <Text style={[styles.kicker, { color: palette.muted }]}>Your lookup</Text>
                  <Text style={noteBoxStyle}>{current.word.definition}</Text>
                </View>
              ) : (
                <View style={styles.block}>
                  {(() => {
                    const sentence = current.word.lookups[0]?.sentence ?? current.word.word;
                    const parts = clozeSentence(current.word.word, sentence);
                    return (
                      <Text style={[styles.prose, { color: palette.ink }]}>
                        {parts ? `${parts.before}________${parts.after}` : sentence}
                      </Text>
                    );
                  })()}
                  <TextInput
                    testID="review-cloze-input"
                    value={clozeInput}
                    onChangeText={setClozeInput}
                    onSubmitEditing={() => handleCheckCloze(current)}
                    placeholder="Type the missing word"
                    placeholderTextColor={palette.muted}
                    autoCapitalize="none"
                    autoCorrect={false}
                    style={inputStyle}
                  />
                  <Text style={[styles.caption, { color: palette.muted }]}>Your meaning: {current.word.definition}</Text>
                  <View style={styles.actions}>
                    <Pressable
                      testID="review-check-word"
                      style={primaryBtnStyle}
                      onPress={() => handleCheckCloze(current)}
                    >
                      <Text style={primaryBtnTextStyle}>Check the word</Text>
                    </Pressable>
                    <Pressable style={secondaryBtnStyle} onPress={() => void applyGrade(current, 1)}>
                      <Text style={secondaryBtnTextStyle}>I don&apos;t remember</Text>
                    </Pressable>
                  </View>
                </View>
              )
            ) : (
              <View style={styles.block}>
                <Text style={[styles.prose, { color: palette.ink }]}>
                  {typeof current.note?.extras.question === "string"
                    ? current.note.extras.question
                    : "What did you write about this line?"}
                </Text>
                {revealed ? (
                  <View style={styles.block}>
                    {recallInput.trim() ? (
                      <View style={styles.block}>
                        <Text style={[styles.kicker, { color: palette.muted }]}>You recalled</Text>
                        <Text style={[styles.bodyText, { color: palette.ink }]}>{recallInput}</Text>
                      </View>
                    ) : null}
                    <Text style={[styles.kicker, { color: palette.muted }]}>Your original note</Text>
                    <Text style={noteBoxStyle}>{current.note?.body ?? ""}</Text>
                    {confidence ? (
                      <Text style={[styles.caption, { color: palette.muted }]}>You chose “{confidence}” before looking.</Text>
                    ) : null}
                  </View>
                ) : (
                  <View style={styles.block}>
                    <TextInput
                      testID="review-recall-input"
                      value={recallInput}
                      onChangeText={setRecallInput}
                      placeholder="Think it through or write a few words…"
                      placeholderTextColor={palette.muted}
                      multiline
                      style={[inputStyle, styles.multiline]}
                    />
                    <View style={styles.confidenceRow}>
                      <Text style={[styles.caption, { color: palette.muted }]}>How sure?</Text>
                      {REVIEW_CONFIDENCE_OPTIONS.map((level) => {
                        const selected = confidence === level;
                        return (
                          <Pressable
                            key={level}
                            testID={`review-confidence-${level.toLowerCase()}`}
                            style={[
                              styles.chip,
                              { borderColor: selected ? palette.ink : palette.line },
                              selected ? { backgroundColor: palette.line } : null,
                            ]}
                            onPress={() => setConfidence(selected ? "" : level)}
                          >
                            <Text style={[styles.chipLabel, { color: palette.ink }, selected ? styles.chipLabelOn : null]}>
                              {level}
                            </Text>
                          </Pressable>
                        );
                      })}
                    </View>
                    <View style={styles.actions}>
                      <Pressable
                        testID="review-reveal"
                        style={primaryBtnStyle}
                        onPress={() => setRevealed(true)}
                      >
                        <Text style={primaryBtnTextStyle}>Reveal note</Text>
                      </Pressable>
                      <Pressable style={secondaryBtnStyle} onPress={() => void applyGrade(current, 1)}>
                        <Text style={secondaryBtnTextStyle}>Forgot</Text>
                      </Pressable>
                    </View>
                  </View>
                )}
              </View>
            )}

            {revealed ? (
              <View style={styles.block}>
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
                        style={[styles.gradeBtn, { borderColor: palette.line }]}
                        onPress={() => void applyGrade(current, grade)}
                      >
                        <Text style={[styles.gradeLabel, { color: palette.ink }]}>{label}</Text>
                        <Text style={[styles.caption, { color: palette.muted }]}>{sub}</Text>
                      </Pressable>
                    );
                  })}
                </View>
              </View>
            ) : null}

            <Pressable onPress={() => jumpToSource(current)}>
              <Text style={[styles.link, { color: palette.accent }]}>View source line ↗</Text>
            </Pressable>
            {renderTiming(current.card)}
          </View>
        )}
        {receipt ? <Text style={[styles.receipt, { color: palette.muted }]}>{receipt}</Text> : null}
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  header: {
    flexDirection: "row",
    alignItems: "center",
    gap: 8,
    paddingHorizontal: 14,
    paddingVertical: 10,
    borderBottomWidth: 1,
  },
  back: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, justifyContent: "center" },
  backLabel: { fontSize: 18 },
  headerTitle: { flex: 1, fontSize: 15, fontWeight: "600" },
  captionLink: { fontSize: 13 },
  content: { padding: 14, gap: 12 },
  card: {
    borderRadius: tokens.radius.card,
    borderWidth: 1,
    padding: 16,
    gap: 12,
  },
  kicker: { fontSize: 11, fontWeight: "600", textTransform: "uppercase" },
  heading: { fontSize: 21, fontWeight: "600" },
  subheading: { fontSize: 14, fontWeight: "600" },
  prose: { fontFamily: "serif", fontSize: 16, lineHeight: 24 },
  bodyText: { fontSize: 15 },
  noteBox: {
    fontFamily: "serif",
    fontSize: 15,
    lineHeight: 22,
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
    borderWidth: 1,
    borderRadius: tokens.radius.chip,
    paddingHorizontal: 12,
    paddingVertical: 6,
  },
  chipLabel: { fontSize: 13 },
  chipLabelOn: { fontWeight: "600" },
  actions: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
  primaryBtn: {
    borderRadius: 8,
    paddingHorizontal: 14,
    paddingVertical: 10,
  },
  primaryBtnText: { fontSize: 14, fontWeight: "600" },
  secondaryBtn: {
    borderWidth: 1,
    borderRadius: 8,
    paddingHorizontal: 14,
    paddingVertical: 10,
  },
  secondaryBtnText: { fontSize: 14 },
  gradeGrid: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
  gradeBtn: {
    flexGrow: 1,
    minWidth: 72,
    alignItems: "center",
    borderWidth: 1,
    borderRadius: 8,
    paddingVertical: 10,
    paddingHorizontal: 6,
    gap: 2,
  },
  gradeLabel: { fontSize: 14, fontWeight: "600" },
  caption: { fontSize: 12 },
  link: { fontSize: 13 },
  timingBox: { borderTopWidth: 1, paddingTop: 10, gap: 6 },
  timingToggle: { fontSize: 12, fontWeight: "600" },
  timingGrid: { gap: 2 },
  scheduledRow: { paddingVertical: 6, borderBottomWidth: 1, gap: 2 },
  receipt: { fontSize: 12, textAlign: "center" },
});
