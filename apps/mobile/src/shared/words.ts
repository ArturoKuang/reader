import type { LookupRecord, WordRecord } from "../contract/types";
import { normalizeWord, wordId } from "../contract/wordId";

export type WordSortOption = "recent" | "alpha" | "page";
export type WordFilterOption = "all" | "learning" | "learned";

export interface WordUndoSnapshot {
  wordId: string;
  previous: WordRecord | null;
}

export interface RecordWordInput {
  word: string;
  definition: string;
  explanation?: string;
  explanationProvider?: string;
  pronunciation?: string;
  partOfSpeech?: string;
  occurrence: LookupRecord;
}

/**
 * Record a word lookup (matching desktop WordStore.record).
 * Auto-saves into the list and returns an Undo snapshot so "Undo save" restores exact prior state.
 */
export function recordWordLookup(
  words: readonly WordRecord[],
  input: RecordWordInput,
): { words: WordRecord[]; entry: WordRecord; undo: WordUndoSnapshot } {
  const normalized = normalizeWord(input.word);
  const id = wordId(input.word) ?? `w_${normalized || input.word.trim().toLowerCase()}`;
  const existingIndex = words.findIndex((item) => item.id === id);
  const previous = existingIndex >= 0 ? cloneWord(words[existingIndex]!) : null;

  let entry: WordRecord;
  let next: WordRecord[];
  if (existingIndex >= 0) {
    const existing = words[existingIndex]!;
    entry = {
      ...existing,
      definition: input.definition.trim() || existing.definition,
      explanation: input.explanation?.trim() || existing.explanation,
      explanationProvider: input.explanationProvider || existing.explanationProvider,
      pronunciation: input.pronunciation || existing.pronunciation,
      partOfSpeech: input.partOfSpeech || existing.partOfSpeech,
      lookups: [input.occurrence, ...existing.lookups],
    };
    next = words.map((item, idx) => (idx === existingIndex ? entry : item));
  } else {
    entry = {
      id,
      word: normalized || input.word.trim(),
      definition: input.definition.trim(),
      ...(input.explanation?.trim() ? { explanation: input.explanation.trim() } : {}),
      ...(input.explanationProvider ? { explanationProvider: input.explanationProvider } : {}),
      ...(input.pronunciation ? { pronunciation: input.pronunciation } : {}),
      ...(input.partOfSpeech ? { partOfSpeech: input.partOfSpeech } : {}),
      learned: false,
      lookups: [input.occurrence],
      extras: {},
    };
    next = [entry, ...words];
  }

  return {
    words: next,
    entry,
    undo: { wordId: id, previous },
  };
}

export function undoWordLookup(words: readonly WordRecord[], undo: WordUndoSnapshot): WordRecord[] {
  if (!undo.previous) {
    return words.filter((item) => item.id !== undo.wordId);
  }
  const exists = words.some((item) => item.id === undo.wordId);
  if (!exists) return [undo.previous, ...words];
  return words.map((item) => (item.id === undo.wordId ? undo.previous! : item));
}

export function toggleWordLearned(words: readonly WordRecord[], id: string): WordRecord[] {
  return words.map((item) => (item.id === id ? { ...item, learned: !item.learned } : item));
}

export function removeWord(words: readonly WordRecord[], id: string): WordRecord[] {
  return words.filter((item) => item.id !== id);
}

export function updateWordExplanation(
  words: readonly WordRecord[],
  id: string,
  update: { definition?: string; explanation?: string; explanationProvider?: string; pronunciation?: string; partOfSpeech?: string },
): WordRecord[] {
  return words.map((item) => {
    if (item.id !== id) return item;
    return {
      ...item,
      ...(update.definition !== undefined && update.definition.trim() ? { definition: update.definition.trim() } : {}),
      ...(update.explanation !== undefined ? { explanation: update.explanation } : {}),
      ...(update.explanationProvider !== undefined ? { explanationProvider: update.explanationProvider } : {}),
      ...(update.pronunciation !== undefined ? { pronunciation: update.pronunciation } : {}),
      ...(update.partOfSpeech !== undefined ? { partOfSpeech: update.partOfSpeech } : {}),
    };
  });
}

function latestLookupDate(word: WordRecord): string {
  let latest = "";
  for (const l of word.lookups) {
    if (l.date > latest) latest = l.date;
  }
  return latest;
}

function firstLookupPage(word: WordRecord): number {
  let min = Number.MAX_SAFE_INTEGER;
  for (const l of word.lookups) {
    if (typeof l.page === "number" && l.page < min) min = l.page;
  }
  return min;
}

export function filterAndSortWords(
  words: readonly WordRecord[],
  options: { query?: string; filter?: WordFilterOption; sort?: WordSortOption },
): WordRecord[] {
  const q = (options.query ?? "").trim().toLowerCase();
  const filter = options.filter ?? "all";
  const sort = options.sort ?? "recent";

  const filtered = words.filter((word) => {
    if (filter === "learned" && !word.learned) return false;
    if (filter === "learning" && word.learned) return false;
    if (!q) return true;
    if (word.word.toLowerCase().includes(q)) return true;
    if (word.definition.toLowerCase().includes(q)) return true;
    if (word.explanation?.toLowerCase().includes(q)) return true;
    return word.lookups.some((l) => l.sentence.toLowerCase().includes(q));
  });

  return [...filtered].sort((a, b) => {
    if (sort === "alpha") return a.word.localeCompare(b.word);
    if (sort === "page") {
      const diff = firstLookupPage(a) - firstLookupPage(b);
      return diff !== 0 ? diff : a.word.localeCompare(b.word);
    }
    const dateDiff = latestLookupDate(b).localeCompare(latestLookupDate(a));
    return dateDiff !== 0 ? dateDiff : a.word.localeCompare(b.word);
  });
}

export interface ExportableWordRow {
  bookTitle: string;
  word: WordRecord;
}

/** Export vocabulary across one or all books as alphabetical Markdown (matching desktop ⇧⌘E). */
export function exportWordsMarkdown(rows: readonly ExportableWordRow[]): string {
  const sorted = [...rows].sort((a, b) => a.word.word.localeCompare(b.word.word));
  const lines: string[] = ["# Vocabulary", ""];
  for (const { bookTitle, word } of sorted) {
    const pos = word.partOfSpeech ? ` *(${word.partOfSpeech})*` : "";
    const status = word.learned ? " ✓" : "";
    lines.push(`## ${word.word}${pos}${status}`);
    if (word.definition) lines.push(word.definition);
    if (word.explanation) {
      lines.push("");
      lines.push(`**In context:** ${word.explanation}`);
    }
    const first = word.lookups[0];
    if (first?.sentence) {
      const loc = typeof first.page === "number" ? `p. ${first.page}` : first.section ?? "";
      lines.push("");
      lines.push(`> ${first.sentence}`);
      lines.push(`— *${bookTitle}*${loc ? `, ${loc}` : ""}`);
    } else {
      lines.push(`— *${bookTitle}*`);
    }
    lines.push("");
  }
  return lines.join("\n").trim() + "\n";
}

function csvCell(value: string): string {
  if (/[",\n\r]/.test(value)) {
    return `"${value.replace(/"/g, '""')}"`;
  }
  return value;
}

/** Export vocabulary as RFC-4180 CSV (matching desktop CSV export). */
export function exportWordsCsv(rows: readonly ExportableWordRow[]): string {
  const sorted = [...rows].sort((a, b) => a.word.word.localeCompare(b.word.word));
  const lines = ["Word,Part of Speech,Definition,In Context,Sentence,Book,Location,Learned"];
  for (const { bookTitle, word } of sorted) {
    const first = word.lookups[0];
    const loc = typeof first?.page === "number" ? `p. ${first.page}` : first?.section ?? "";
    lines.push(
      [
        word.word,
        word.partOfSpeech ?? "",
        word.definition,
        word.explanation ?? "",
        first?.sentence ?? "",
        bookTitle,
        loc,
        word.learned ? "yes" : "no",
      ]
        .map(csvCell)
        .join(","),
    );
  }
  return lines.join("\n") + "\n";
}

function cloneWord(word: WordRecord): WordRecord {
  return {
    ...word,
    lookups: word.lookups.map((l) => ({ ...l, extras: { ...l.extras } })),
    extras: { ...word.extras },
  };
}
