/**
 * Sorts notes into subjects by the words they share. It runs on this device and gives the same
 * answer every time, so a note does not wander from group to group.
 * Mirrors `NoteIdeas.swift`; keep the two alike.
 */
import { connectedTo, sameNote } from "./noteText";
import { subjectWords, type EarlierNote } from "./relatedNotes";

/** Notes that share a subject, wherever they were written. */
export interface NoteIdea {
  name: string;
  notes: EarlierNote[];
}

export const REST_OF_IDEAS = "Everything else";

export function booksIn({ notes }: NoteIdea): number {
  return new Set(notes.map((note) => note.book)).size;
}

interface Item {
  note: EarlierNote;
  strength: Map<string, number>;
  surfaces: Map<string, string[]>;
  phrases: Map<string, Set<string>>;
}

export function groupIdeas(notes: readonly EarlierNote[], limit = 12): NoteIdea[] {
  const items = [...notes].sort((a, b) => compare(b.updated, a.updated) || compare(b.id, a.id)).map(itemOf);
  let left = [...items];
  const ideas: { name: string; members: Item[] }[] = [];
  while (ideas.length < limit) {
    const stem = subjectOf(left);
    if (stem === null) break;
    const members = left.filter((item) => item.strength.has(stem));
    ideas.push({ name: nameOf(stem, members), members });
    left = left.filter((item) => !members.includes(item));
  }
  // A connection the reader made says more than a shared word.
  for (const item of [...left]) {
    const near = connectedTo(item.note, notes);
    const home = ideas.find((idea) => idea.members.some((member) => near.some((note) => sameNote(note, member.note))));
    if (!home) continue;
    home.members.push(item);
    left = left.filter((other) => other !== item);
  }
  // Two subjects can end up with the same name.
  const groups: NoteIdea[] = [];
  for (const { name, members } of ideas) {
    const found = items.filter((item) => members.includes(item)).map((item) => item.note);
    const same = groups.find((group) => group.name === name);
    if (same) same.notes.push(...found);
    else groups.push({ name, notes: found });
  }
  groups.sort((a, b) => booksIn(b) - booksIn(a) || b.notes.length - a.notes.length || compare(a.name, b.name));
  return left.length ? [...groups, { name: REST_OF_IDEAS, notes: left.map((item) => item.note) }] : groups;
}

/** The word that ties the most notes together, best of all across books. */
function subjectOf(items: readonly Item[]): string | null {
  const found = new Map<string, { total: number; notes: number; books: Set<string> }>();
  for (const { note, strength } of items) {
    for (const [stem, value] of strength) {
      const entry = found.get(stem) ?? { total: 0, notes: 0, books: new Set<string>() };
      entry.total += value;
      entry.notes += 1;
      entry.books.add(note.book);
      found.set(stem, entry);
    }
  }
  let best: { stem: string; score: number } | null = null;
  for (const [stem, { total, notes, books }] of found) {
    if (notes < 2 || total < 2) continue;
    // A word in nearly every note names the shelf, not a subject.
    const share = items.length > 5 ? notes / items.length : 0;
    const score = total * (1 + 0.5 * (books.size - 1)) * (share > 0.6 ? 0.4 : 1);
    if (!best || score > best.score || (score === best.score && stem < best.stem)) best = { stem, score };
  }
  return best?.stem ?? null;
}

function itemOf(note: EarlierNote): Item {
  const item: Item = { note, strength: new Map(), surfaces: new Map(), phrases: new Map() };
  // The reader's own words count most. The meaning of a kept word is the dictionary's.
  const parts: [string, number][] = [
    [note.word ?? "", 1], [note.question ?? "", 1.5], [note.word ? "" : note.body, 1.5], [note.quote, note.word ? 0.6 : 1],
  ];
  for (const [text, value] of parts) {
    for (const part of text.split(/[.,;:!?—()“”"\n]+/)) {
      let before: { surface: string; stem: string } | null = null;
      for (const word of subjectWords(part)) {
        if (word.stem.length < 4) {
          before = null;
          continue;
        }
        const said = item.strength.get(word.stem) ?? 0;
        // In the reader's words and in the passage: this is what the note is about.
        item.strength.set(word.stem, value < said ? 2 : value);
        item.surfaces.set(word.stem, [...item.surfaces.get(word.stem) ?? [], word.surface.toLowerCase()]);
        if (before && part.includes(`${before.surface} ${word.surface}`)) {
          const phrase = `${before.surface} ${word.surface}`.toLowerCase();
          for (const stem of [before.stem, word.stem]) item.phrases.set(stem, new Set([...item.phrases.get(stem) ?? [], phrase]));
        }
        before = word;
      }
    }
  }
  return item;
}

/** The form the notes use most. When they nearly all say "natural selection", that is the name. */
function nameOf(stem: string, items: readonly Item[]): string {
  const phrase = mostCommon(items.flatMap((item) => [...item.phrases.get(stem) ?? []]));
  if (phrase && phrase.count > 1 && phrase.count * 3 >= items.length * 2) return capitalized(phrase.word);
  return capitalized(mostCommon(items.flatMap((item) => item.surfaces.get(stem) ?? []))?.word ?? stem);
}

function mostCommon(words: readonly string[]): { word: string; count: number } | null {
  const counts = new Map<string, number>();
  for (const word of words) counts.set(word, (counts.get(word) ?? 0) + 1);
  return [...counts].map(([word, count]) => ({ word, count }))
    .sort((a, b) => b.count - a.count || a.word.length - b.word.length || compare(a.word, b.word))[0] ?? null;
}

function capitalized(text: string): string {
  return text.slice(0, 1).toUpperCase() + text.slice(1);
}

function compare(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

/** The order the passages come in the book. */
export function inReadingOrder(notes: readonly EarlierNote[]): EarlierNote[] {
  return notes.map((note) => ({ note, at: spotOf(note) })).sort((a, b) => {
    for (let index = 0; index < Math.max(a.at.length, b.at.length); index += 1) {
      const step = (a.at[index] ?? 0) - (b.at[index] ?? 0);
      if (step) return step;
    }
    return 0;
  }).map(({ note }) => note);
}

function spotOf({ cfi, page }: EarlierNote): number[] {
  const article = cfi?.match(/^mdloc\(s=(\d+)(?:.*,o=(\d+))?/);
  if (article) return [Number(article[1]) + 1, Number(article[2] ?? 0)];
  // The chapter, then the way down to the first character.
  const chapter = cfi?.match(/^epubcfi\(\/6\/(\d+)[^!]*!([^,)]*),?([^,)]*)/);
  if (chapter) return [Number(chapter[1]) / 2, ...`${chapter[2]}${chapter[3]}`.replace(/\[[^\]]*\]/g, "").match(/\d+/g)?.map(Number) ?? []];
  return [page ?? Number.MAX_SAFE_INTEGER];
}
