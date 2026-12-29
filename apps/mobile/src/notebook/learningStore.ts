import AsyncStorage from "@react-native-async-storage/async-storage";
import type { NoteRecord, WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { cardFromExtra, dueCards, initialCard, type FSRSCard, type ReviewItemKind } from "./fsrs";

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
  const map = await storedCards();
  delete map[cardKey(bookFingerprint, itemId)];
  await AsyncStorage.setItem(STORAGE_KEY, JSON.stringify(map));
}

export async function updateReviewCard(bookFingerprint: string, card: FSRSCard): Promise<void> {
  const map = await storedCards();
  map[cardKey(bookFingerprint, card.id)] = card;
  await AsyncStorage.setItem(STORAGE_KEY, JSON.stringify(map));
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

export async function buildReviewLists(
  sources: readonly BookReviewSource[],
  nowSeconds = Date.now() / 1_000,
): Promise<{ due: DueReviewItem[]; scheduled: DueReviewItem[] }> {
  const stored = await loadCardMap();
  const effective: LearningCardMap = { ...stored };
  const itemsByKey = new Map<string, { book: LibraryBook; note?: NoteRecord; word?: WordRecord }>();

  for (const source of sources) {
    const fp = source.book.fingerprint;
    for (const note of source.notes) {
      if (!note.body.trim()) continue;
      const key = cardKey(fp, note.id);
      itemsByKey.set(key, { book: source.book, note });
      const remote = cardFromExtra(note.extras.fsrs, note.id, "note");
      if (remote) effective[key] = preferCard(remote, effective[key]);
    }
    for (const word of source.words) {
      const key = cardKey(fp, word.id);
      itemsByKey.set(key, { book: source.book, word });
      const remote = cardFromExtra(word.extras.fsrs, word.id, "word");
      if (remote) effective[key] = preferCard(remote, effective[key]);
    }
  }

  const scheduled: DueReviewItem[] = [];
  for (const [key, entry] of itemsByKey.entries()) {
    const card = effective[key];
    if (!card) continue;
    scheduled.push({ key, book: entry.book, card, note: entry.note, word: entry.word });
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
