import type { BookmarkRecord, HighlightRecord, MarkRecord, NoteRecord, WordRecord } from "../contract/types";

export interface BookShelf {
  lastColor: number;
  highlights: HighlightRecord[];
  notes: NoteRecord[];
  words?: WordRecord[];
  bookmarks?: BookmarkRecord[];
  marks?: MarkRecord[];
  /** Per-page PDF rotation degrees (90, 180, 270), keyed by 1-based page number string. */
  rotations?: Record<string, number>;
}

export function emptyShelf(): BookShelf {
  return { lastColor: 1, highlights: [], notes: [] };
}

export function parseShelf(raw: string | null): BookShelf {
  if (!raw) return emptyShelf();
  try {
    const value = JSON.parse(raw) as Partial<BookShelf>;
    const lastColor = value.lastColor;
    const shelf: BookShelf = {
      lastColor: typeof lastColor === "number" && lastColor >= 1 && lastColor <= 6 ? lastColor : 1,
      highlights: Array.isArray(value.highlights) ? value.highlights : [],
      notes: Array.isArray(value.notes) ? value.notes : [],
    };
    if (Array.isArray(value.words)) shelf.words = value.words;
    if (Array.isArray(value.bookmarks)) shelf.bookmarks = value.bookmarks;
    if (Array.isArray(value.marks)) shelf.marks = value.marks;
    if (value.rotations && typeof value.rotations === "object" && !Array.isArray(value.rotations)) {
      const cleaned: Record<string, number> = {};
      for (const [k, v] of Object.entries(value.rotations)) {
        if (typeof v === "number" && Number.isFinite(v)) {
          const normalized = ((Math.round(v) % 360) + 360) % 360;
          if (normalized !== 0) cleaned[k] = normalized;
        }
      }
      if (Object.keys(cleaned).length > 0) shelf.rotations = cleaned;
    }
    return shelf;
  } catch {
    return emptyShelf();
  }
}

export function serializeShelf(shelf: BookShelf): string {
  return JSON.stringify(shelf);
}

export function shelfKey(fingerprint: string): string {
  return `reader.book.${fingerprint}`;
}
