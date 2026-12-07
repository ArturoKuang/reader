import type { HighlightRecord, LookupRecord, NoteRecord, WordRecord } from "../contract/types";
import type { BookShelf } from "../shared/shelf";
import { mergeSyncRecords } from "./mergeShelf";
import { wordFromPayload } from "./payload";
import type { LocalRecord } from "./storage";

export interface BookAnnotationsSnapshot {
  shelf: BookShelf;
  highlights: HighlightRecord[];
  notes: NoteRecord[];
  words: WordRecord[];
}

function lookupFromPayload(id: string, payload: LocalRecord["payload"]): { wordId: string; lookup: LookupRecord } | null {
  const wordId = typeof payload.wordId === "string" ? payload.wordId : null;
  const date = typeof payload.date === "string" ? payload.date : null;
  if (!wordId || !date) return null;
  const text = (key: string) => (typeof payload[key] === "string" ? (payload[key] as string) : "");
  const lookup: LookupRecord = {
    id,
    quote: text("quote"),
    prefix: text("prefix"),
    suffix: text("suffix"),
    sentence: text("sentence"),
    date,
    extras: {},
  };
  if (typeof payload.page === "number") lookup.page = payload.page;
  if (typeof payload.section === "string") lookup.section = payload.section;
  return { wordId, lookup };
}

/**
 * Single source of truth combining a book's local shelf and synced engine records
 * into unified highlights, notes, and words (with lookups attached).
 */
export function resolveBookAnnotations(
  localShelf: BookShelf,
  syncRecords: readonly LocalRecord[],
  mergeShelf?: (shelf: BookShelf) => BookShelf,
): BookAnnotationsSnapshot {
  const shelf = mergeShelf ? mergeShelf(localShelf) : mergeSyncRecords(localShelf, syncRecords);
  const words = new Map<string, WordRecord>();
  const lookups = new Map<string, LookupRecord[]>();

  for (const record of syncRecords) {
    if (record.deleted) continue;
    if (record.kind === "word") {
      const word = wordFromPayload(record.id, record.payload);
      if (word) words.set(word.id, word);
    } else if (record.kind === "lookup") {
      const parsed = lookupFromPayload(record.id, record.payload);
      if (parsed) {
        const list = lookups.get(parsed.wordId) ?? [];
        list.push(parsed.lookup);
        lookups.set(parsed.wordId, list);
      }
    }
  }
  for (const word of words.values()) {
    word.lookups = lookups.get(word.id) ?? [];
  }

  return {
    shelf,
    highlights: shelf.highlights,
    notes: shelf.notes,
    words: [...words.values()],
  };
}
