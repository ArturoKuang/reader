/** The text of an open book by sentence. Mirrors the reading half of `NoteEchoes.swift` and `ReadingLine.swift`. */
import { readable, sentenceRanges, type TextRange, type TextSlice } from "./passageText";

/** Part of the text of one page, chapter or article section. */
export interface TextPlace extends TextRange {
  page?: number;
  spineIndex?: number;
  markdownSection?: number;
}

export interface BookSentence extends TextRange {
  /** What it says, without the line breaks of its page. */
  text: string;
}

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

export function sentencesOf(slice: TextSlice): BookSentence[] {
  const whole = slice.lines ?? slice.text;
  return blocksOf(slice).flatMap((block) => sentenceRanges(whole.slice(block.start, block.end)).map((range) => {
    const [start, end] = [block.start + range.start, block.start + range.end];
    return { start, end, text: readable(whole.slice(start, end)) };
  }));
}

/** The sentence at the top of the page, which is how a reader recognises where they were. */
export function readingLine(slice: TextSlice, offset: number): BookSentence | null {
  let fallback: BookSentence | null = null;
  for (const sentence of sentencesOf(slice)) {
    const { start, end, text } = sentence;
    // With only its last words on the page, a sentence is behind the reader.
    if (end - Math.max(offset, start) <= (end - start) / 3) continue;
    const words = text.split(" ").length;
    if (words > 3 && /[.!?…”"’')]$/.test(text)) return sentence;
    if (!fallback && words > 1) fallback = sentence;
  }
  return fallback;
}

/** The letters of a text and where each one is, without the spaces and hyphens that break its lines. */
function lettersOf(text: string): { letters: string; at: number[] } {
  let letters = "";
  const at: number[] = [];
  for (let index = 0; index < text.length; index += 1) {
    const unit = text[index]!;
    if (/[\s\u00ad-]/.test(unit)) continue;
    // One device reads "fi" where another reads the single letter "\ufb01".
    const plain = unit < "\u0080" ? unit : unit.normalize("NFKC");
    letters += plain;
    for (let count = 0; count < plain.length; count += 1) at.push(index);
  }
  return { letters, at };
}

/** Where a line that another device remembers is in this text. The start of a long line is enough. */
export function findLine(text: string, line: string, before = ""): TextRange | null {
  const { letters, at } = lettersOf(text);
  const lead = lettersOf(before).letters;
  // The large first letter of a chapter can be somewhere else in the text of one of them.
  for (const [skipped, words] of [[lead, line], ["", line], ["", line.replace(/^\s*\S+/, "")]] as const) {
    const wanted = lettersOf(words).letters.slice(0, 80);
    const start = wanted ? letters.indexOf(skipped + wanted) : -1;
    if (start >= 0) return { start: at[start + skipped.length]!, end: at[start + skipped.length + wanted.length - 1]! + 1 };
  }
  return null;
}

/** The words before a sentence, if they are needed to tell it from the same sentence elsewhere in the text. */
export function leadOf({ text }: TextSlice, { start, end }: TextRange): string | undefined {
  const said = text.slice(start, end);
  return text.indexOf(said) === text.lastIndexOf(said) ? undefined : text.slice(Math.max(0, start - 40), start);
}
