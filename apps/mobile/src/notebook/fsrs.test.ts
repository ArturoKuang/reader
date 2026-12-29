import assert from "node:assert/strict";
import { test } from "node:test";
import type { WordRecord } from "../contract/types";
import {
  DAY_SECONDS,
  cardFromExtra,
  clozeMatches,
  clozePrompt,
  clozeSentence,
  deferToTomorrow,
  dueCards,
  initialCard,
  intervalLabel,
  recallProbability,
  schedule,
  wordReviewCue,
} from "./fsrs";

const BASE = 1_760_000_000;

test("FSRS-6 schedule matches ReaderCore Swift golden values", () => {
  const card = initialCard("n1", "note", BASE);
  const day4 = BASE + 4 * DAY_SECONDS;
  const r = recallProbability(4, 3.17);
  assert.ok(r > 0.85 && r < 0.9);

  const forgot = schedule(card, 1, day4, "Blank");
  const good = schedule(card, 3, day4, "Sure");
  const easy = schedule(card, 4, day4, "Sure");

  assert.equal(forgot.retry, true);
  assert.equal(intervalLabel(forgot), "This session");
  assert.equal(good.turn, 1);
  // Identical to ReaderCore FSRSTests output (12.645354 / 5.269948)
  assert.equal(good.stability, 12.645354);
  assert.equal(good.difficulty, 5.269948);
  assert.equal(easy.stability, 20.916391);
  assert.equal(easy.difficulty, 3.688024);
  assert.equal(intervalLabel(good), "13 days");

  const deferred = deferToTomorrow(forgot, day4);
  assert.equal(deferred.retry, false);
  assert.equal(intervalLabel(deferred), "Tomorrow");
});

test("dueCards puts non-retries before retries", () => {
  const fresh = initialCard("fresh", "note", BASE - 4 * DAY_SECONDS);
  const retry = schedule(initialCard("retry", "word", BASE - 5 * DAY_SECONDS), 1, BASE - 10);
  const future = initialCard("future", "note", BASE);
  const due = dueCards([retry, future, fresh], BASE);
  assert.deepEqual(
    due.map((c) => c.id),
    ["fresh", "retry"],
  );
});

test("cardFromExtra parses valid FSRS-6 JSON and ignores invalid objects", () => {
  const parsed = cardFromExtra(
    {
      kind: "note",
      stability: 12.645354,
      difficulty: 5.269948,
      retrievability: 1,
      last: BASE,
      due: BASE + 13 * DAY_SECONDS,
      retry: false,
      turn: 1,
      grade: 3,
      confidence: "Sure",
    },
    "n1",
    "note",
  );
  assert.equal(parsed?.stability, 12.645354);
  assert.equal(parsed?.lastGrade, 3);
  assert.equal(parsed?.lastConfidence, "Sure");
  assert.equal(cardFromExtra({ bad: true }, "n1", "note"), null);
});

test("clozeSentence and clozeMatches handle punctuation and inflection", () => {
  const cloze = clozeSentence("scarcity", "Population meets scarcity in every habitat.");
  assert.deepEqual(cloze, {
    before: "Population meets ",
    match: "scarcity",
    after: " in every habitat.",
  });
  assert.equal(clozeMatches("Scarcity.", "scarcity"), true);
  assert.equal(clozeMatches("adapted", "adapt"), true);
  assert.equal(clozeMatches("abundance", "scarcity"), false);
});

test("word prompts keep the source, hide repeated answers, and use the meaning when needed", () => {
  const other = { id: "l_other", page: 2, quote: "toss", sentence: "He tossed a ball.", date: "", prefix: "", suffix: "", extras: {} };
  const line = { ...other, id: "l_2", page: 3, quote: "Throw", sentence: "Throw it, then throw it farther." };
  const word: WordRecord = {
    id: "w_throw", word: "throw", definition: "A throw sends a ball through the air.",
    learned: false, lookups: [other, line], extras: {},
  };
  const cue = wordReviewCue(word);
  assert.equal(cue.lookup, line);
  assert.equal(cue.prompt, "________ it, then ________ it farther.");
  assert.equal(cue.hint, "A ________ sends a ball through the air.");
  assert.equal(cue.answer, line.sentence);
  assert.equal(cue.meaning, word.definition);
  const partial = { ...other, id: "l_part", quote: "throwing", sentence: "Try throwing it." };
  assert.deepEqual(wordReviewCue({ ...word, lookups: [partial, other, line] }), cue);
  const fallback = wordReviewCue({ ...word, lookups: [other] });
  assert.equal(fallback.prompt, null);
  assert.equal(fallback.lookup, undefined);
  assert.equal(fallback.answer, word.word);
  assert.equal(fallback.canRecall, true);
  const noSource = { ...word, lookups: [{ ...line, sentence: "Throw." }], definition: "No dictionary entry." };
  assert.equal(wordReviewCue(noSource).canRecall, false);
  assert.equal(wordReviewCue({ ...noSource, definition: "Throw!" }).canRecall, false);
  assert.equal(wordReviewCue({ ...noSource, explanation: "Send a ball through the air." }).hint, "Send a ball through the air.");
});

test("clozePrompt preserves spelling and masks all whole words", () => {
  assert.equal(clozePrompt("art", "Part of the Art of art."), "Part of the ________ of ________.");
  assert.equal(clozePrompt("a+b", "a+b, A+B."), "________, ________.");
  assert.equal(clozePrompt("çay", "İstanbul’da ÇAY."), "İstanbul’da ________.");
  assert.equal(clozePrompt("読書", "今日は読書日和だ"), "今日は________日和だ");
  assert.equal(clozePrompt("", "a word"), null);
  assert.equal(clozePrompt("else", "a word"), null);
});

test("clozeSentence prefers a whole word while keeping the original spelling and offsets", () => {
  assert.deepEqual(clozeSentence("art", "Part of the Art of reading."), {
    before: "Part of the ", match: "Art", after: " of reading.",
  });
  assert.deepEqual(clozeSentence("a+b", "aaab, a+b."), { before: "aaab, ", match: "a+b", after: "." });
  assert.deepEqual(clozeSentence("çay", "İstanbul’da ÇAY."), { before: "İstanbul’da ", match: "ÇAY", after: "." });
  // Like Reader on Mac, use the literal match when there are no word breaks.
  assert.deepEqual(clozeSentence("読書", "今日は読書日和だ"), { before: "今日は", match: "読書", after: "日和だ" });
});
