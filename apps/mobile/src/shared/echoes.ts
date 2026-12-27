/**
 * Finds where the reader's earlier notes come up again in the open book. Every note is shown at
 * most once, where it fits best, so the page stays quiet. It compares words on this device.
 * Mirrors `NoteEchoes.swift`; keep the two alike.
 */
import { lettersOf, readable, sentenceRanges, type TextRange, type TextSlice } from "./passageText";
import { stems, type EarlierNote } from "./relatedNotes";

export interface EchoSentence extends TextRange {
  slice: TextSlice;
  text: string;
  /** The page, or the part of a book without pages. */
  place: number;
}

/** A line that touches something the reader already wrote about somewhere else. */
export interface NoteEcho {
  note: EarlierNote;
  sentence: EchoSentence;
}

/** Marks this close together would read as noise. */
const apart = 8;
/** Within about three pages of a note, the reader still remembers writing it. */
const fresh = 40;

/** Gives the screen a turn. A long book takes a second or two to compare. */
type Pause = () => Promise<void>;
const breathe: Pause = () => new Promise((resolve) => setTimeout(resolve, 0));
const STEP = 250;

/**
 * The paragraphs of a page. A printed page breaks its text at every line, so a line well short of
 * the others, such as a heading or the last of a paragraph, ends one. An article has a paragraph on
 * every line, and a chapter says where its paragraphs start.
 */
function blocksOf(slice: TextSlice): TextRange[] {
  const text = slice.lines ?? slice.text;
  if (slice.blocks) return slice.blocks.map((start, index) => ({ start, end: slice.blocks![index + 1] ?? text.length }));
  const lines: TextRange[] = [];
  for (let start = 0; start <= text.length; ) {
    const end = text.indexOf("\n", start);
    lines.push({ start, end: end < 0 ? text.length : end });
    start = (end < 0 ? text.length : end) + 1;
  }
  if (slice.page === undefined) return lines;
  const said = lines.map((line) => text.slice(line.start, line.end).trim());
  const full = Math.floor((Math.max(0, ...said.map((line) => line.length)) * 3) / 5);
  const blocks: TextRange[] = [];
  let start = 0;
  said.forEach((line, index) => {
    const next = said[index + 1];
    // The title at the top of a page is in capitals, and the text under it goes on from the page before.
    const title = !/\p{Ll}/u.test(line);
    if (next !== undefined && line && next && !(line.length < full && (title || !/^\p{Ll}/u.test(next)))) return;
    blocks.push({ start, end: lines[index]!.end });
    start = lines[index]!.end + 1;
  });
  return blocks;
}

/** The sentences long enough to be about something. */
export async function echoSentences(slices: readonly TextSlice[], pause: Pause = breathe): Promise<EchoSentence[]> {
  const found: EchoSentence[] = [];
  let done = 0;
  for (const [index, slice] of slices.entries()) {
    const place = slice.page ?? (slice.spineIndex ?? slice.markdownSection ?? index) + 1;
    const whole = slice.lines ?? slice.text;
    for (const block of blocksOf(slice)) {
      for (const range of sentenceRanges(whole.slice(block.start, block.end))) {
        const [start, end] = [block.start + range.start, block.start + range.end];
        const text = readable(whole.slice(start, end));
        if (text.split(" ").length >= 5) found.push({ slice, start, end, text, place });
      }
    }
    if (found.length - done > STEP * 4) {
      done = found.length;
      await pause();
    }
  }
  return found;
}

export async function findEchoes(
  sentences: readonly EchoSentence[], notes: readonly EarlierNote[], here: string, limit = 60, pause: Pause = breathe,
): Promise<NoteEcho[]> {
  const candidates = notes.filter((note) => !note.word).map((note) => {
    const [passage, said] = [stems(note.quote), stems(`${note.question ?? ""} ${note.body}`)];
    return { note, passage, all: new Set([...passage, ...said]), subject: new Set([...passage].filter((term) => said.has(term))) };
  });
  const vocabulary = new Set(candidates.flatMap(({ all }) => [...all]));
  if (!vocabulary.size || sentences.length < 2) return [];
  const places = new Map<string, number[]>();
  for (const [index, sentence] of sentences.entries()) {
    for (const term of stems(sentence.text)) {
      if (!vocabulary.has(term)) continue;
      const known = places.get(term);
      if (known) known.push(index);
      else places.set(term, [index]);
    }
    if (index % STEP === STEP - 1) await pause();
  }
  // 1 for a word in a single sentence, 0 for a word in all of them.
  const scale = Math.log(sentences.length);
  const weight = (term: string) => 1 - Math.log(places.get(term)?.length ?? 1) / scale;

  // Where this book's own notes are.
  const lines = new Map<string, number[]>();
  const letters = candidates.some(({ note }) => note.book === here) ? sentences.map(({ text }) => lettersOf(text).units) : [];
  for (const { note } of candidates) {
    if (note.book !== here) continue;
    const quote = lettersOf(note.quote).units;
    // The sentence already has a note of its own.
    lines.set(note.id, !quote ? [] : sentences.flatMap(({ place }, index) => {
      if (note.page !== undefined && note.page !== place) return [];
      const line = letters[index]!;
      return line && (quote.includes(line) || line.includes(quote)) ? [index] : [];
    }));
    await pause();
  }
  const taken = new Set([...lines.values()].flat());

  const best: { index: number; score: number; note: EarlierNote }[] = [];
  for (const { note, all, subject } of candidates) {
    const own = note.book === here ? lines.get(note.id) ?? [] : [];
    const scores = new Map<number, { total: number; shared: number; named: boolean }>();
    for (const term of all) {
      const value = weight(term);
      const named = term.length >= 4 && value >= 0.5 && subject.has(term);
      for (const index of places.get(term) ?? []) {
        const score = scores.get(index) ?? { total: 0, shared: 0, named: false };
        scores.set(index, { total: score.total + value, shared: score.shared + 1, named: score.named || named });
      }
    }
    let top: { index: number; score: number } | null = null;
    for (const [index, { total, shared, named }] of scores) {
      if (taken.has(index) || own.some((at) => Math.abs(at - index) <= fresh)) continue;
      if (!((shared >= 2 && total >= 1.1) || (named && total >= 0.5))) continue;
      if (!top || total > top.score || (total === top.score && index < top.index)) top = { index, score: total };
    }
    if (top) best.push({ ...top, note });
  }

  const kept: typeof best = [];
  best.sort((a, b) => b.score - a.score || a.index - b.index || (a.note.updated < b.note.updated ? 1 : -1));
  for (const echo of best) {
    if (kept.length >= limit) break;
    if (kept.every((other) => Math.abs(other.index - echo.index) >= apart)) kept.push(echo);
  }
  return kept.sort((a, b) => a.index - b.index).map(({ index, note }) => ({ note, sentence: sentences[index]! }));
}
