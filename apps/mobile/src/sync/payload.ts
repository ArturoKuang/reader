import { isHighlightColor, type HighlightRecord, type JsonValue, type LookupRecord, type NoteRecord, type WordRecord } from "../contract/types";
import { asJsonObject } from "./canonical";
import { wordId } from "./ids";
import type {
  HighlightPayload,
  JsonObject,
  Locator,
  LookupPayload,
  NotePayload,
  PositionPayload,
  WordPayload,
} from "./wire";

function copyExtras(extras: { [key: string]: JsonValue } | undefined): { [key: string]: JsonValue } {
  return { ...(extras ?? {}) };
}

function withOptionals(target: Record<string, unknown>, source: object): void {
  for (const [key, value] of Object.entries(source)) {
    if (value !== undefined) target[key] = value;
  }
}

export function highlightToPayload(highlight: HighlightRecord): JsonObject {
  const payload: HighlightPayload = {
    color: highlight.color,
    quote: highlight.quote,
    prefix: highlight.prefix,
    suffix: highlight.suffix,
    extras: copyExtras(highlight.extras),
  };
  withOptionals(payload as unknown as Record<string, unknown>, {
    page: highlight.page,
    cfi: highlight.cfi,
    section: highlight.section,
    rects: highlight.rects,
    noteId: highlight.noteId,
  });
  return asJsonObject(payload);
}

export function noteToPayload(note: NoteRecord): JsonObject {
  const payload: NotePayload = {
    quote: note.quote,
    prefix: note.prefix,
    suffix: note.suffix,
    ai: note.ai,
    scope: note.scope,
    body: note.body,
    extras: copyExtras(note.extras),
  };
  withOptionals(payload as unknown as Record<string, unknown>, {
    page: note.page,
    cfi: note.cfi,
    section: note.section,
    created: note.created,
    updated: note.updated,
    provider: note.provider,
    highlightId: note.highlightId,
  });
  return asJsonObject(payload);
}

/** Lookups stay separate records. They are not nested in the word payload. */
export function wordToPayload(word: WordRecord): JsonObject {
  const payload: WordPayload = {
    word: word.word,
    definition: word.definition,
    learned: word.learned,
    extras: copyExtras(word.extras),
  };
  withOptionals(payload as unknown as Record<string, unknown>, {
    explanation: word.explanation,
    explanationProvider: word.explanationProvider,
    pronunciation: word.pronunciation,
    partOfSpeech: word.partOfSpeech,
  });
  const expectedId = wordId(word.word);
  if (expectedId === null || word.id !== expectedId) {
    throw new Error("word id must be w_ plus normalizeWord(word)");
  }
  return asJsonObject(payload);
}

export function lookupToPayload(wordIdValue: string, lookup: LookupRecord): JsonObject {
  const payload: LookupPayload = {
    wordId: wordIdValue,
    quote: lookup.quote,
    prefix: lookup.prefix,
    suffix: lookup.suffix,
    sentence: lookup.sentence,
    date: lookup.date,
    extras: copyExtras(lookup.extras),
  };
  withOptionals(payload as unknown as Record<string, unknown>, {
    page: lookup.page,
    cfi: lookup.cfi,
    section: lookup.section,
  });
  return asJsonObject(payload);
}

/** What a position says besides its locator, for the library of another device. Kept in `extras`. */
export interface PlaceRead {
  /** When the reader was here. */
  read: string;
  /** The sentence at the top of the page, and the chapter it is in. */
  line?: string;
  section?: string;
  /** What comes just before the line, when its chapter has the same line more than once. */
  before?: string;
  /** How far through the book, from 0 to 1. */
  fraction?: number;
}

const MAX_LINE = 300;

export function positionToPayload(bookId: string, deviceId: string, locator: Locator, place?: PlaceRead): PositionPayload {
  const extras: { [key: string]: JsonValue } = {};
  if (place) {
    extras.read = place.read;
    if (place.line) extras.line = place.line.length > MAX_LINE ? place.line.slice(0, MAX_LINE).replace(/\s+\S*$/, "") : place.line;
    if (place.section) extras.section = place.section;
    if (place.line && place.before) extras.before = place.before;
    if (place.fraction !== undefined) extras.fraction = Math.round(place.fraction * 10_000) / 10_000;
  }
  return { bookId, deviceId, locator, extras };
}

/** Null for a position from a version of Reader that did not say when it was read. */
export function placeFromPayload(payload: JsonObject): PlaceRead | null {
  const extras = payload.extras as { [key: string]: JsonValue } | undefined;
  const read = asString(extras?.read);
  if (!extras || !read || Number.isNaN(Date.parse(read))) return null;
  return {
    read, line: asString(extras.line) || undefined, section: asString(extras.section) || undefined,
    before: asString(extras.before) || undefined, fraction: asNumber(extras.fraction),
  };
}

function asString(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function asNumber(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

function asRects(value: unknown): number[][] {
  if (!Array.isArray(value)) return [];
  return value.filter((item): item is number[] => Array.isArray(item) && item.every((n) => typeof n === "number"));
}

function extrasOf(payload: JsonObject): { [key: string]: JsonValue } {
  const extras = payload.extras;
  if (!extras || typeof extras !== "object" || Array.isArray(extras)) return {};
  return { ...(extras as { [key: string]: JsonValue }) };
}

/** Rebuild a highlight from a pulled or persisted payload. */
export function highlightFromPayload(id: string, payload: JsonObject): HighlightRecord | null {
  const quote = asString(payload.quote);
  const prefix = asString(payload.prefix);
  const suffix = asString(payload.suffix);
  const color = asNumber(payload.color);
  if (quote === undefined || prefix === undefined || suffix === undefined || color === undefined) return null;
  if (!isHighlightColor(color)) return null;
  const record: HighlightRecord = {
    id,
    color,
    quote,
    prefix,
    suffix,
    rects: asRects(payload.rects),
    extras: extrasOf(payload),
  };
  const page = asNumber(payload.page);
  const cfi = asString(payload.cfi);
  const section = asString(payload.section);
  const noteId = asString(payload.noteId);
  if (page !== undefined) record.page = page;
  if (cfi !== undefined) record.cfi = cfi;
  if (section !== undefined) record.section = section;
  if (noteId !== undefined) record.noteId = noteId;
  return record;
}

/** Rebuild a note from a pulled or persisted payload. */
export function noteFromPayload(id: string, payload: JsonObject): NoteRecord | null {
  const quote = asString(payload.quote);
  const prefix = asString(payload.prefix);
  const suffix = asString(payload.suffix);
  const body = asString(payload.body);
  if (quote === undefined || prefix === undefined || suffix === undefined || body === undefined) return null;
  const record: NoteRecord = {
    id,
    quote,
    prefix,
    suffix,
    ai: payload.ai === true,
    scope: asString(payload.scope) ?? "passage",
    body,
    extras: extrasOf(payload),
  };
  const page = asNumber(payload.page);
  const cfi = asString(payload.cfi);
  const section = asString(payload.section);
  const created = asString(payload.created);
  const updated = asString(payload.updated);
  const provider = asString(payload.provider);
  const highlightId = asString(payload.highlightId);
  if (page !== undefined) record.page = page;
  if (cfi !== undefined) record.cfi = cfi;
  if (section !== undefined) record.section = section;
  if (created !== undefined) record.created = created;
  if (updated !== undefined) record.updated = updated;
  if (provider !== undefined) record.provider = provider;
  if (highlightId !== undefined) record.highlightId = highlightId;
  return record;
}

/** Rebuild a saved word from a pulled or persisted payload. Lookups are attached by the caller. */
export function wordFromPayload(id: string, payload: JsonObject): WordRecord | null {
  const word = asString(payload.word);
  const definition = asString(payload.definition);
  if (word === undefined || definition === undefined) return null;
  const record: WordRecord = {
    id,
    word,
    definition,
    learned: payload.learned === true,
    lookups: [],
    extras: extrasOf(payload),
  };
  const explanation = asString(payload.explanation);
  const explanationProvider = asString(payload.explanationProvider);
  const pronunciation = asString(payload.pronunciation);
  const partOfSpeech = asString(payload.partOfSpeech);
  if (explanation !== undefined) record.explanation = explanation;
  if (explanationProvider !== undefined) record.explanationProvider = explanationProvider;
  if (pronunciation !== undefined) record.pronunciation = pronunciation;
  if (partOfSpeech !== undefined) record.partOfSpeech = partOfSpeech;
  return record;
}

