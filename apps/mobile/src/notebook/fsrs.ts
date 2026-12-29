import type { WordRecord } from "../contract/types";

/**
 * FSRS-6 DSR scheduler matching `Packages/ReaderCore/Sources/ReaderCore/FSRS.swift`
 * and `docs/redesign/final/review.js`.
 */

export type ReviewItemKind = "note" | "word";
export type FSRSGrade = 1 | 2 | 3 | 4;
export type ReviewConfidence = "" | "Sure" | "Shaky" | "Blank";

export interface FSRSCard {
  id: string;
  itemKind: ReviewItemKind;
  stability: number;
  difficulty: number;
  retrievability: number;
  lastReviewedAt: number; // epoch seconds
  dueAt: number; // epoch seconds
  retry: boolean;
  turn: number;
  lastGrade?: FSRSGrade;
  lastConfidence: ReviewConfidence;
}

export const FSRS_DECAY = 0.1542;
export const FSRS_FACTOR = Math.pow(0.9, -1 / FSRS_DECAY) - 1;
export const DAY_SECONDS = 86_400;
export const FSRS_GRADES: readonly { grade: FSRSGrade; label: string }[] = [
  { grade: 1, label: "Forgot" },
  { grade: 2, label: "Hard" },
  { grade: 3, label: "Good" },
  { grade: 4, label: "Easy" },
];
export const REVIEW_CONFIDENCE_OPTIONS: readonly Exclude<ReviewConfidence, "">[] = ["Sure", "Shaky", "Blank"];

function roundMetric(value: number, scale = 1_000_000): number {
  return Math.round(value * scale) / scale;
}

function bounded(value: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, value));
}

export function initialCard(
  id: string,
  itemKind: ReviewItemKind,
  nowSeconds: number,
  initialDays = 3,
): FSRSCard {
  const now = roundMetric(nowSeconds, 1_000);
  return {
    id,
    itemKind,
    stability: 3.17,
    difficulty: 5.28,
    retrievability: 1,
    lastReviewedAt: now,
    dueAt: now + initialDays * DAY_SECONDS,
    retry: false,
    turn: 0,
    lastConfidence: "",
  };
}

export function recallProbability(elapsedDaysValue: number, stability: number): number {
  const safeDays = Math.max(0, elapsedDaysValue);
  const safeStability = Math.max(0.01, stability);
  return Math.pow(1 + FSRS_FACTOR * (safeDays / safeStability), -FSRS_DECAY);
}

export function elapsedDays(card: FSRSCard, nowSeconds: number): number {
  return Math.max(0, (nowSeconds - card.lastReviewedAt) / DAY_SECONDS);
}

export function schedule(
  card: FSRSCard,
  grade: FSRSGrade,
  nowSeconds: number,
  confidence: ReviewConfidence = "",
): FSRSCard {
  const s = Math.max(0.01, card.stability);
  const d = card.difficulty;
  const days = elapsedDays(card, nowSeconds);
  const r = recallProbability(days, s);
  const delta = (-3.0194 * (grade - 3) * (10 - d)) / 9;
  const difficulty = bounded(
    0.999 * (d + delta) + 0.001 * (6.4133 - Math.exp(0.8334 * 3) + 1),
    1,
    10,
  );
  let stability: number;
  if (days < 1) {
    const gain = Math.exp(0.5425 * (grade - 3 + 0.0912)) * Math.pow(s, -0.0658);
    stability = s * (grade === 1 ? gain : Math.max(1, gain));
  } else if (grade === 1) {
    stability = Math.min(
      s,
      1.4835 * Math.pow(d, -0.0614) * (Math.pow(s + 1, 0.2629) - 1) * Math.exp((1 - r) * 1.6483),
    );
  } else {
    const multiplier = grade === 2 ? 0.6014 : grade === 4 ? 1.8729 : 1;
    stability = s * (1 + Math.exp(1.8722) * (11 - d) * Math.pow(s, -0.1666) * Math.expm1((1 - r) * 0.796) * multiplier);
  }
  stability = roundMetric(bounded(stability, 0.01, 36_500));
  const roundedDifficulty = roundMetric(difficulty);
  const roundedNow = roundMetric(nowSeconds, 1_000);
  const interval = Math.max(1, Math.round(stability));
  return {
    ...card,
    stability,
    difficulty: roundedDifficulty,
    retrievability: 1,
    lastReviewedAt: roundedNow,
    lastGrade: grade,
    lastConfidence: confidence,
    dueAt: grade === 1 ? roundedNow : roundedNow + interval * DAY_SECONDS,
    retry: grade === 1,
    turn: card.turn + 1,
  };
}

export function dueCards(cards: readonly FSRSCard[], nowSeconds: number): FSRSCard[] {
  return cards
    .filter((card) => card.dueAt <= nowSeconds)
    .sort((lhs, rhs) => {
      if (lhs.retry !== rhs.retry) return lhs.retry ? 1 : -1;
      if (lhs.retry && rhs.retry) return lhs.lastReviewedAt - rhs.lastReviewedAt;
      if (lhs.dueAt !== rhs.dueAt) return lhs.dueAt - rhs.dueAt;
      return lhs.id < rhs.id ? -1 : lhs.id > rhs.id ? 1 : 0;
    });
}

export function intervalLabel(scheduled: FSRSCard): string {
  if (scheduled.retry) return "This session";
  const days = Math.max(1, Math.round((scheduled.dueAt - scheduled.lastReviewedAt) / DAY_SECONDS));
  if (days === 1) return "Tomorrow";
  if (days > 59) return `${Math.round(days / 30)} months`;
  return `${days} days`;
}

export function deferToTomorrow(card: FSRSCard, nowSeconds: number): FSRSCard {
  return {
    ...card,
    retry: false,
    dueAt: roundMetric(nowSeconds, 1_000) + DAY_SECONDS,
  };
}

export function cardFromExtra(
  raw: unknown,
  id: string,
  itemKind: ReviewItemKind,
): FSRSCard | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const obj = raw as Record<string, unknown>;
  const stability = typeof obj.stability === "number" ? obj.stability : null;
  const difficulty = typeof obj.difficulty === "number" ? obj.difficulty : null;
  const last = typeof obj.last === "number" ? obj.last : null;
  const due = typeof obj.due === "number" ? obj.due : null;
  const turn = typeof obj.turn === "number" ? obj.turn : null;
  if (stability === null || difficulty === null || last === null || due === null || turn === null) {
    return null;
  }
  const kindRaw = obj.kind === "word" || obj.kind === "note" ? obj.kind : itemKind;
  const gradeRaw =
    obj.grade === 1 || obj.grade === 2 || obj.grade === 3 || obj.grade === 4
      ? obj.grade
      : undefined;
  const confRaw =
    obj.confidence === "Sure" || obj.confidence === "Shaky" || obj.confidence === "Blank"
      ? obj.confidence
      : "";
  return {
    id,
    itemKind: kindRaw,
    stability,
    difficulty,
    retrievability: typeof obj.retrievability === "number" ? obj.retrievability : 1,
    lastReviewedAt: last,
    dueAt: due,
    retry: obj.retry === true,
    turn,
    lastGrade: gradeRaw,
    lastConfidence: confRaw,
  };
}

function wordPatterns(word: string) {
  const literal = word.replace(/[.*+?^$()|[\]{}\\]/g, "\\$&");
  return {
    whole: new RegExp("(^|[^\\p{L}\\p{N}])(" + literal + ")(?![\\p{L}\\p{N}])", "giu"),
    exact: new RegExp(literal, "giu"),
  };
}

export function clozeSentence(
  word: string,
  sentence: string,
): { before: string; match: string; after: string } | null {
  const trimmed = word.trim();
  if (!trimmed || !sentence) return null;
  // Match the Mac's whole-word preference, falling back to a literal match
  // for scripts without word breaks. Find offsets in the original sentence.
  const patterns = wordPatterns(trimmed);
  const whole = patterns.whole.exec(sentence);
  const found = whole ?? patterns.exact.exec(sentence);
  if (!found) return null;
  const idx = found.index + (whole?.[1]?.length ?? 0);
  const match = whole?.[2] ?? found[0];
  return {
    before: sentence.slice(0, idx),
    match,
    after: sentence.slice(idx + match.length),
  };
}

/** A second occurrence in the sentence or the definition would give away the answer. */
export function clozePrompt(word: string, text: string, allowEmbedded = true): string | null {
  const term = word.trim();
  if (!term || !text) return null;
  const { whole, exact } = wordPatterns(term);
  const masked = text.replace(whole, "$1________");
  if (masked !== text) return masked;
  if (!allowEmbedded) return null;
  const fallback = text.replace(exact, "________");
  return fallback === text ? null : fallback;
}

/** Keep the prompt, the answer and the book link on the same lookup as the Mac. */
export function wordReviewCue(word: WordRecord) {
  const useful = (text: string) => /[\p{L}\p{N}]/u.test(text);
  const definition = word.definition.trim();
  const meaning = definition && definition !== "No dictionary entry." ? definition : word.explanation?.trim() ?? "";
  const masked = clozePrompt(word.word, meaning) ?? meaning;
  const hint = useful(masked) ? masked : null;
  // Prefer a complete word in a later lookup to a partial match in the first.
  for (const allowEmbedded of [false, true]) {
    for (const lookup of word.lookups) {
      const prompt = clozePrompt(word.word, lookup.sentence, allowEmbedded);
      if (prompt && useful(prompt)) return { lookup, prompt, answer: lookup.sentence, meaning, hint, canRecall: true };
    }
  }
  const lookup = word.lookups.find((entry) => entry.quote.toLowerCase().includes(word.word.toLowerCase()));
  return { lookup, prompt: null, answer: word.word, meaning, hint, canRecall: !!hint };
}

function normalizeWord(value: string): string {
  return value.trim().replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, "").toLowerCase();
}

function stem(word: string): string {
  if (word.length <= 4) return word;
  for (const suffix of ["ings", "ing", "ied", "ies", "ed", "es", "s"]) {
    if (word.endsWith(suffix) && word.length - suffix.length >= 3) {
      return word.slice(0, -suffix.length);
    }
  }
  return word;
}

export function clozeMatches(typed: string, expected: string): boolean {
  const lhs = normalizeWord(typed);
  const rhs = normalizeWord(expected);
  if (!lhs || !rhs) return false;
  if (lhs === rhs) return true;
  return stem(lhs) === stem(rhs) && Math.min(lhs.length, rhs.length) >= 4;
}
