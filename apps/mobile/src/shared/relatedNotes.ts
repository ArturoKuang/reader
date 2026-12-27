/**
 * Finds the reader's own earlier writing about the passage in front of them. It compares words,
 * runs on this device and needs no model. Mirrors `RelatedNotes.swift`; keep the two alike.
 */
import type { NoteRecord, PassageAnchor, WordRecord } from "../contract/types";
import { connectedTo, readNote, sameNote, type NoteConnection } from "./noteText";
import { lettersOf, looseRange, readable } from "./passageText";
import type { BookShelf } from "./shelf";

/** A note, or a word kept with its meaning, from any book in the library. */
export interface EarlierNote {
  id: string;
  /** What is marked on the page: the note itself, or the place a word was kept from. */
  mark: string;
  book: string;
  bookTitle: string;
  /** The book's file, as a link to this note names it. */
  path: string;
  /** The book's own words the note is about. For a kept word, the sentence it was in. */
  quote: string;
  /** What the reader wrote, or the meaning they kept. */
  body: string;
  word?: string;
  question?: string;
  connections?: NoteConnection[];
  updated: string;
  page?: number;
  cfi?: string;
  section?: string;
}

/** "This book, page 12", or another book's title. */
export function placeOf(note: EarlierNote, here: string): string {
  if (note.book !== here) return note.bookTitle;
  const spot = note.page ? `page ${note.page}` : note.section;
  return spot ? `This book, ${spot}` : "This book";
}

export interface RelatedNote {
  note: EarlierNote;
  /** Why it is shown: the part of the note's own passage that touches this one. */
  reason: string;
  score: number;
}

const ignored = new Set((
  "the a an and or of to in is are was were be been being it its that this these those for not no nor with as at by on so but if then than " +
  "he she they you we i his her their our your my me him them us who whom whose which what when where why how all any some each every both few " +
  "more most much many such only own same other another one two three first last from into over under about after before again against between " +
  "through during above below up down out off here there have has had having do does did doing done can could will would shall should may might " +
  "must also just even still yet very too quite rather because while although though however therefore thus hence since until upon within without " +
  "thing things something anything nothing way ways make makes made making take takes taken get gets got give gives given go goes going come comes " +
  "say says said saying mean means meant see seen know known think thought like well new old good great little long people person time times year years " +
  "day days part parts place case cases kind sort lot lots really never always often sometimes perhaps already almost enough else ever"
).split(" "));
const endings = ["ations", "ation", "ments", "ment", "ingly", "ings", "ing", "edly", "ies", "ied", "ed", "ly", "es", "s", "e"];

const known = new Map<string, string>();

/** A light stem, so "checks", "checked" and "checking" agree. */
export function stem(word: string): string {
  let value = known.get(word);
  if (value === undefined) {
    // A book repeats its words, and working one out is slow on a phone.
    if (known.size > 40_000) known.clear();
    value = stemOf(word);
    known.set(word, value);
  }
  return value;
}

function stemOf(word: string): string {
  let value = word.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "");
  const ending = endings.find((end) => value.length - end.length >= 4 && value.endsWith(end));
  if (ending) {
    value = value.slice(0, -ending.length);
    if (ending === "ies" || ending === "ied") value += "y";
  }
  // "stopping" and "stop".
  const last = value[value.length - 1];
  if (value.length > 4 && last === value[value.length - 2] && !"aeiouls".includes(last!)) value = value.slice(0, -1);
  return value;
}

export function subjectWords(text: string): { surface: string; stem: string }[] {
  const found = [];
  for (const part of text.split(/[^\p{L}’']+/u)) {
    const surface = part.replace(/^['’]+|['’]+$/g, "").replace(/['’]s$/, "");
    if (surface.length > 2 && !ignored.has(surface.toLowerCase())) found.push({ surface, stem: stem(surface) });
  }
  return found;
}

export function stems(text: string): Set<string> {
  return new Set(subjectWords(text).map((word) => word.stem));
}

function touches(passage: string, quote: string): boolean {
  if (!lettersOf(quote).units) return false;
  return looseRange(quote, passage) !== null || looseRange(passage, quote) !== null;
}

/** `here` is the fingerprint of the open book. */
export function findRelated(
  passage: string, notes: readonly EarlierNote[], here: string, { excluding, limit = 2 }: { excluding?: string; limit?: number } = {},
): RelatedNote[] {
  const wanted = stems(passage);
  if (!wanted.size || limit <= 0) return [];
  const indexed = notes.map((note) => ({
    note,
    passage: stems(`${note.quote} ${note.word ?? ""}`),
    said: stems(`${note.body} ${note.question ?? ""}`),
  }));
  // A word most notes share says little about any of them.
  const seen = new Map<string, number>();
  for (const item of indexed) {
    for (const term of new Set([...item.passage, ...item.said])) seen.set(term, (seen.get(term) ?? 0) + 1);
  }
  const weight = (term: string) => 1 / Math.sqrt(Math.max(seen.get(term) ?? 1, 1));

  const isHere = (note: EarlierNote) => note.book === here && !note.word && touches(passage, note.quote);
  const linked = notes.filter((note) => (note.id === excluding ? note.book === here : isHere(note))).flatMap((note) => connectedTo(note, notes));

  const found: RelatedNote[] = [];
  for (const { note, passage: about, said } of indexed) {
    if (note.id === excluding) continue;
    if (isHere(note)) {
      found.push({ note, reason: "You wrote this here", score: 100 });
      continue;
    }
    if (linked.some((other) => sameNote(other, note))) {
      found.push({ note, reason: "You connected these", score: 50 });
      continue;
    }
    const inPassage = [...wanted].filter((term) => about.has(term));
    const inWords = [...wanted].filter((term) => said.has(term) && !about.has(term));
    const kept = note.word ? [...stems(note.word)] : [];
    if (kept.length && kept.every((term) => wanted.has(term))) {
      found.push({ note, reason: `You kept “${note.word}”`, score: 1.5 });
      continue;
    }
    // One shared word is chance unless it is unusual. Two or more are a subject.
    const shared = [...inPassage, ...inWords];
    const unusual = shared.some((term) => term.length >= 5 && (seen.get(term) ?? 0) <= 3 && said.has(term));
    if (shared.length < 2 && !(shared.length === 1 && unusual)) continue;
    const score = inPassage.reduce((sum, term) => sum + weight(term), 0) + inWords.reduce((sum, term) => sum + weight(term) * 0.8, 0);
    if (score >= 0.7) found.push({ note, reason: reasonFor(note, wanted), score });
  }
  return found
    .sort((a, b) => b.score - a.score || compare(b.note.updated, a.note.updated) || compare(b.note.book + b.note.id, a.note.book + a.note.id))
    .slice(0, limit);
}

function compare(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

/** The clause of the note's passage that shares the most with this one, or else the shared word. */
function reasonFor(note: EarlierNote, wanted: ReadonlySet<string>): string {
  let best = { text: "", shared: 0 };
  for (const clause of note.quote.split(/[,;:.!?—()\n]+/)) {
    const shared = [...stems(clause)].filter((term) => wanted.has(term)).length;
    if (shared > best.shared) best = { text: clause.trim(), shared };
  }
  if (best.shared) return `“${shorten(best.text, 46, wanted)}”`;
  const term = subjectWords(`${note.question ?? ""} ${note.body}`).find((word) => wanted.has(word.stem));
  return term ? `Also about “${term.surface.toLowerCase()}”` : "Related";
}

/** Keeps the shared word in view when a clause is too long to show whole. */
function shorten(text: string, limit: number, wanted: ReadonlySet<string>): string {
  if (text.length <= limit) return text;
  const words = text.split(" ").filter(Boolean);
  let first = Math.max(0, words.findIndex((word) => [...stems(word)].some((term) => wanted.has(term))));
  let last = first;
  let length = words[first]!.length;
  for (let grew = true; grew; ) {
    grew = false;
    if (last + 1 < words.length && length + words[last + 1]!.length + 1 <= limit) {
      last += 1;
      length += words[last]!.length + 1;
      grew = true;
    }
    if (first > 0 && length + words[first - 1]!.length + 1 <= limit) {
      first -= 1;
      length += words[first]!.length + 1;
      grew = true;
    }
  }
  return (first > 0 ? "…" : "") + words.slice(first, last + 1).join(" ") + (last + 1 < words.length ? "…" : "");
}

/** The book a note is in. */
export interface NoteBook {
  fingerprint: string;
  title: string;
  filename: string;
}

function bookOf({ fingerprint, title, filename }: NoteBook): Pick<EarlierNote, "book" | "bookTitle" | "path"> {
  return { book: fingerprint, bookTitle: title, path: filename || title };
}

export function earlierNote(note: NoteRecord, book: NoteBook): EarlierNote | null {
  const { question, words, connections } = readNote(note.body);
  const body = words.trim();
  if (!body && !question) return null;
  return {
    id: note.id, mark: note.id, ...bookOf(book), quote: readable(note.quote), body, question, ...(connections.length ? { connections } : {}),
    updated: note.updated ?? note.created ?? "", ...spotOf(note),
  };
}

export function earlierWord(word: WordRecord, book: NoteBook): EarlierNote | null {
  const meaning = word.explanation?.trim() || word.definition.trim();
  const lookup = word.lookups[0];
  if (!meaning || !lookup) return null;
  return { id: word.id, mark: lookup.id, ...bookOf(book), quote: lookup.sentence, body: meaning, word: word.word, updated: lookup.date, ...spotOf(lookup) };
}

function spotOf({ page, cfi, section }: PassageAnchor): Pick<EarlierNote, "page" | "cfi" | "section"> {
  return { page, cfi, section };
}

export function earlierNotes(shelf: Pick<BookShelf, "notes" | "words">, book: NoteBook): EarlierNote[] {
  return [
    ...shelf.notes.map((note) => earlierNote(note, book)),
    ...(shelf.words ?? []).map((word) => earlierWord(word, book)),
  ].filter((note): note is EarlierNote => note !== null);
}
