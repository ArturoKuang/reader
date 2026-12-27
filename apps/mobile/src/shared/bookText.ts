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
export function readingLine(slice: TextSlice, offset: number): string | null {
  let fallback: string | null = null;
  for (const { start, end, text } of sentencesOf(slice)) {
    // With only its last words on the page, a sentence is behind the reader.
    if (end - Math.max(offset, start) <= (end - start) / 3) continue;
    const words = text.split(" ").length;
    if (words > 3 && /[.!?…”"’')]$/.test(text)) return text;
    if (!fallback && words > 1) fallback = text;
  }
  return fallback;
}
