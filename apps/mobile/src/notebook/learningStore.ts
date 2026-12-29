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

// A book may already carry a schedule. Removing the phone's copy cannot
// remove that schedule. Keep the previous local grade intact while paused.
function isPaused(value: unknown): value is { pausedHere: true; previous?: unknown } {
  return !!value && typeof value === "object" && "pausedHere" in value && value.pausedHere === true;
}

export async function setReviewPaused(key: string, paused: boolean): Promise<void> {
  const map = await storedCards();
  const current = map[key];
  if (paused) {
    if (isPaused(current)) return;
    map[key] = { pausedHere: true, previous: current };
  } else {
    if (!isPaused(current)) return;
    if (current.previous === undefined) delete map[key];
    else map[key] = current.previous;
  }
  await AsyncStorage.setItem(STORAGE_KEY, JSON.stringify(map));
}

type Membership = "local" | "book" | "paused";
export type ReviewMembership = Record<string, Membership>;

// Notebook controls and the Library queue must agree, including when a
// newer schedule arrives with the book while reviews are paused here.
async function reviewEntries(sources: readonly BookReviewSource[]) {
  const stored = await storedCards();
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
  for (const [key, entry] of await reviewEntries([source])) result[key] = entry.status;
  return result;
}

export async function buildReviewLists(
  sources: readonly BookReviewSource[],
  nowSeconds = Date.now() / 1_000,
): Promise<{ due: DueReviewItem[]; scheduled: DueReviewItem[] }> {
  const scheduled: DueReviewItem[] = [];
  for (const { item, status } of (await reviewEntries(sources)).values()) {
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
