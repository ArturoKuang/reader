import AsyncStorage from "@react-native-async-storage/async-storage";
import type { NoteRecord, WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { cardFromExtra, dueCards, initialCard, wordReviewCue, type FSRSCard, type ReviewItemKind } from "./fsrs";

const STORAGE_KEY = "reader.learning.v1";

export type LearningCardMap = Record<string, FSRSCard>; // key = `${bookFingerprint}::${itemId}`

export interface DueReviewItem {
  key: string;
  book: LibraryBook;
  card: FSRSCard;
  note?: NoteRecord;
  word?: WordRecord;
}

export function cardKey(bookFingerprint: string, itemId: string): string {
  return `${bookFingerprint}::${itemId}`;
}

function isValidCard(value: unknown): value is FSRSCard {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const obj = value as Record<string, unknown>;
  return (
    typeof obj.id === "string" &&
    (obj.itemKind === "note" || obj.itemKind === "word") &&
    typeof obj.stability === "number" &&
    typeof obj.difficulty === "number" &&
    typeof obj.lastReviewedAt === "number" &&
    typeof obj.dueAt === "number" &&
    typeof obj.turn === "number"
  );
}

// Only a missing key is an empty collection. A failed read must never
// turn the next grade into a replacement for the whole review history.
async function storedCards(): Promise<Record<string, unknown>> {
  const raw = await AsyncStorage.getItem(STORAGE_KEY);
  if (raw === null) return {};
  const parsed: unknown = JSON.parse(raw);
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("Unreadable review history");
  }
  return parsed as Record<string, unknown>;
}

export async function loadCardMap(): Promise<LearningCardMap> {
  const result: LearningCardMap = {};
  for (const [key, value] of Object.entries(await storedCards())) {
    if (isValidCard(value)) result[key] = value;
  }
  return result;
}

export async function saveCardMap(map: LearningCardMap): Promise<void> {
  await AsyncStorage.setItem(STORAGE_KEY, JSON.stringify(map));
}

// All books share one storage value. An action in Notebook can follow a
// grade before its write has finished, even though the views are separate.
let pendingChange = Promise.resolve();
function changeCards(change: (map: Record<string, unknown>) => boolean): Promise<boolean> {
  const task = pendingChange.then(async () => {
    const map = await storedCards();
    if (!change(map)) return false;
    await AsyncStorage.setItem(STORAGE_KEY, JSON.stringify(map));
    return true;
  });
  pendingChange = task.then(() => undefined, () => undefined);
  return task;
}

function preferCard(candidate: FSRSCard, existing: FSRSCard | undefined): FSRSCard {
  if (!existing) return candidate;
  if (candidate.turn !== existing.turn) {
    return candidate.turn > existing.turn ? candidate : existing;
  }
  return candidate.lastReviewedAt > existing.lastReviewedAt ? candidate : existing;
}

export async function enrollInReview(
  bookFingerprint: string,
  itemId: string,
  itemKind: ReviewItemKind,
  nowSeconds = Date.now() / 1_000,
): Promise<FSRSCard> {
  const card = initialCard(itemId, itemKind, nowSeconds);
  await updateReviewCard(bookFingerprint, card);
  return card;
}

export async function removeFromReview(bookFingerprint: string, itemId: string): Promise<void> {
  await changeCards((map) => {
    delete map[cardKey(bookFingerprint, itemId)];
    return true;
  });
}

export async function updateReviewCard(bookFingerprint: string, card: FSRSCard): Promise<void> {
  await changeCards((map) => {
    map[cardKey(bookFingerprint, card.id)] = card;
    return true;
  });
}

export async function isItemInReview(bookFingerprint: string, itemId: string): Promise<boolean> {
  const map = await loadCardMap();
  return Boolean(map[cardKey(bookFingerprint, itemId)]);
}

export interface BookReviewSource {
  book: LibraryBook;
  notes: readonly NoteRecord[];
  words: readonly WordRecord[];
}

// A book may already carry a schedule. Removing the phone's copy cannot
// remove that schedule. Keep the previous local grade intact while paused.
function isPaused(value: unknown): value is { pausedHere: true; previous?: unknown } {
  return !!value && typeof value === "object" && "pausedHere" in value && value.pausedHere === true;
}

export async function setReviewPaused(key: string, paused: boolean): Promise<void> {
  await changeCards((map) => {
    const current = map[key];
    if (paused) {
      if (isPaused(current)) return false;
      map[key] = { pausedHere: true, previous: current };
    } else {
      if (!isPaused(current)) return false;
      if (current.previous === undefined) delete map[key];
      else map[key] = current.previous;
    }
    return true;
  });
}

type Membership = "local" | "book" | "paused";
export type ReviewMembership = Record<string, Membership>;

// Notebook controls and the Library queue must agree, including when a
// newer schedule arrives with the book while reviews are paused here.
function reviewEntries(sources: readonly BookReviewSource[], stored: Record<string, unknown>) {
  const entries = new Map<string, { item: DueReviewItem; status: Membership }>();
  function add(key: string, source: Omit<DueReviewItem, "key" | "card">, remote: FSRSCard | null) {
    const value = stored[key];
    const local = isPaused(value) ? value.previous : value;
    const saved = isValidCard(local) ? local : undefined;
    const card = remote ? preferCard(remote, saved) : saved;
    if (!card) return;
    const status = isPaused(value) ? "paused" : remote ? "book" : "local";
    entries.set(key, { item: { key, ...source, card }, status });
  }
  for (const source of sources) {
    const fp = source.book.fingerprint;
    for (const note of source.notes) {
      if (!note.body.trim()) continue;
      add(cardKey(fp, note.id), { book: source.book, note }, cardFromExtra(note.extras.fsrs, note.id, "note"));
    }
    for (const word of source.words) {
      add(cardKey(fp, word.id), { book: source.book, word }, cardFromExtra(word.extras.fsrs, word.id, "word"));
    }
  }
  return entries;
}

export async function reviewMembership(source: BookReviewSource): Promise<ReviewMembership> {
  const result: ReviewMembership = {};
  for (const [key, entry] of reviewEntries([source], await storedCards())) result[key] = entry.status;
  return result;
}

function sameReview(a: DueReviewItem, b: DueReviewItem): boolean {
  const fields: (keyof FSRSCard)[] = [
    "id", "itemKind", "turn", "retry", "lastReviewedAt", "dueAt", "lastConfidence", "lastGrade",
    "stability", "difficulty", "retrievability",
  ];
  if (fields.some((field) => a.card[field] !== b.card[field])) return false;
  if (a.word && b.word) {
    const before = wordReviewCue(a.word);
    const after = wordReviewCue(b.word);
    return a.word.word === b.word.word && before.answer === after.answer && before.meaning === after.meaning;
  }
  return !!a.note && !!b.note && a.note.body === b.note.body && a.note.quote === b.note.quote
    && a.note.extras.question === b.note.extras.question;
}

// A trip to the source can change the answer, schedule or enrollment.
// Return false without writing if the reader would grade a different card.
export function saveReviewIfCurrent(
  source: BookReviewSource,
  shown: DueReviewItem,
  next: FSRSCard,
): Promise<boolean> {
  return changeCards((map) => {
    const entry = reviewEntries([source], map).get(shown.key);
    if (!entry || entry.status === "paused" || !sameReview(shown, entry.item)) return false;
    if (next.id !== shown.card.id || next.itemKind !== shown.card.itemKind) return false;
    map[shown.key] = next;
    return true;
  });
}

export async function buildReviewLists(
  sources: readonly BookReviewSource[],
  nowSeconds = Date.now() / 1_000,
): Promise<{ due: DueReviewItem[]; scheduled: DueReviewItem[] }> {
  const scheduled: DueReviewItem[] = [];
  for (const { item, status } of reviewEntries(sources, await storedCards()).values()) {
    if (status !== "paused") scheduled.push(item);
  }
  scheduled.sort((a, b) => a.card.dueAt - b.card.dueAt);

  const dueIds = new Set(
    dueCards(
      scheduled.map((item) => ({ ...item.card, id: item.key })),
      nowSeconds,
    ).map((card) => card.id),
  );
  const due = scheduled
    .filter((item) => dueIds.has(item.key))
    .sort((a, b) => {
      if (a.card.retry !== b.card.retry) return a.card.retry ? 1 : -1;
      if (a.card.retry && b.card.retry) return a.card.lastReviewedAt - b.card.lastReviewedAt;
      if (a.card.dueAt !== b.card.dueAt) return a.card.dueAt - b.card.dueAt;
      return a.key < b.key ? -1 : a.key > b.key ? 1 : 0;
    });

  return { due, scheduled };
}
