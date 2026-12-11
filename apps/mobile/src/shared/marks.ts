import type { BookmarkRecord, MarkRecord, ReadingLocator } from "../contract/types";

export const GLOBAL_MARKS_STORAGE_KEY = "reader.globalMarks.v1";

/** Uppercase A–Z are global cross-book marks; lowercase a–z and digits are book-local marks. */
export function isGlobalMarkKey(key: string): boolean {
  return /^[A-Z]$/.test(key);
}

export function isValidMarkKey(key: string): boolean {
  return /^[a-zA-Z0-9]$/.test(key);
}

export function upsertMark(marks: readonly MarkRecord[], next: MarkRecord): MarkRecord[] {
  const filtered = marks.filter((item) => item.key !== next.key);
  return [next, ...filtered].sort((a, b) => a.key.localeCompare(b.key));
}

export function removeMark(marks: readonly MarkRecord[], key: string): MarkRecord[] {
  return marks.filter((item) => item.key !== key);
}

export function parseGlobalMarks(raw: string | null): MarkRecord[] {
  if (!raw) return [];
  try {
    const parsed = JSON.parse(raw) as unknown;
    if (!Array.isArray(parsed)) return [];
    return parsed.filter(
      (item): item is MarkRecord =>
        typeof item === "object" &&
        item !== null &&
        typeof (item as MarkRecord).key === "string" &&
        typeof (item as MarkRecord).bookId === "string",
    );
  } catch {
    return [];
  }
}

export function serializeGlobalMarks(marks: readonly MarkRecord[]): string {
  return JSON.stringify(marks);
}

export function findBookmarkAt(
  bookmarks: readonly BookmarkRecord[],
  location: { page?: number; cfi?: string; anchor?: string; section?: string },
): BookmarkRecord | undefined {
  if (typeof location.page === "number" && location.page > 0) {
    return bookmarks.find((bm) => bm.page === location.page);
  }
  if (location.cfi) {
    return bookmarks.find((bm) => bm.cfi === location.cfi);
  }
  if (location.anchor) {
    return bookmarks.find((bm) => bm.anchor === location.anchor);
  }
  if (location.section) {
    return bookmarks.find((bm) => bm.section === location.section);
  }
  return undefined;
}

export function toggleBookmark(
  bookmarks: readonly BookmarkRecord[],
  input: {
    id: string;
    label: string;
    page?: number;
    cfi?: string;
    anchor?: string;
    section?: string;
    scrollFraction?: number;
    created: string;
  },
): { bookmarks: BookmarkRecord[]; added: boolean } {
  const existing = findBookmarkAt(bookmarks, input);
  if (existing) {
    return {
      bookmarks: bookmarks.filter((bm) => bm.id !== existing.id),
      added: false,
    };
  }
  const record: BookmarkRecord = {
    id: input.id,
    label: input.label,
    ...(typeof input.page === "number" ? { page: input.page } : {}),
    ...(input.cfi ? { cfi: input.cfi } : {}),
    ...(input.anchor ? { anchor: input.anchor } : {}),
    ...(input.section ? { section: input.section } : {}),
    ...(typeof input.scrollFraction === "number" ? { scrollFraction: input.scrollFraction } : {}),
    created: input.created,
  };
  return {
    bookmarks: [record, ...bookmarks],
    added: true,
  };
}

export function removeBookmark(bookmarks: readonly BookmarkRecord[], id: string): BookmarkRecord[] {
  return bookmarks.filter((bm) => bm.id !== id);
}

export interface NavigationHistory {
  back: ReadingLocator[];
  forward: ReadingLocator[];
}

export function emptyHistory(): NavigationHistory {
  return { back: [], forward: [] };
}

function sameLocator(a: ReadingLocator, b: ReadingLocator): boolean {
  if (a.format !== b.format) return false;
  if (a.format === "pdf" && b.format === "pdf") return a.page === b.page;
  if (a.format === "epub" && b.format === "epub") return a.cfi === b.cfi;
  if (a.format === "markdown" && b.format === "markdown") {
    return a.anchor === b.anchor && Math.abs((a.progression ?? 0) - (b.progression ?? 0)) < 0.02;
  }
  return false;
}

/** Record current position before jumping to a new destination (like macOS Back/Forward stack). */
export function recordJump(history: NavigationHistory, from: ReadingLocator | null): NavigationHistory {
  if (!from) return history;
  const top = history.back[history.back.length - 1];
  if (top && sameLocator(top, from)) return { back: history.back, forward: [] };
  const nextBack = [...history.back, from].slice(-50);
  return { back: nextBack, forward: [] };
}

export function stepBack(
  history: NavigationHistory,
  current: ReadingLocator | null,
): { history: NavigationHistory; target: ReadingLocator | null } {
  if (history.back.length === 0) return { history, target: null };
  const target = history.back[history.back.length - 1]!;
  const back = history.back.slice(0, -1);
  const forward = current ? [...history.forward, current].slice(-50) : history.forward;
  return { history: { back, forward }, target };
}

export function stepForward(
  history: NavigationHistory,
  current: ReadingLocator | null,
): { history: NavigationHistory; target: ReadingLocator | null } {
  if (history.forward.length === 0) return { history, target: null };
  const target = history.forward[history.forward.length - 1]!;
  const forward = history.forward.slice(0, -1);
  const back = current ? [...history.back, current].slice(-50) : history.back;
  return { history: { back, forward }, target };
}

export function rotatePage(
  rotations: Readonly<Record<string, number>> | undefined,
  page: number,
  deltaDegrees: 90 | -90,
): Record<string, number> {
  const key = String(page);
  const current = rotations?.[key] ?? 0;
  const nextDeg = (((current + deltaDegrees) % 360) + 360) % 360;
  const next: Record<string, number> = { ...(rotations ?? {}) };
  if (nextDeg === 0) delete next[key];
  else next[key] = nextDeg;
  return next;
}
