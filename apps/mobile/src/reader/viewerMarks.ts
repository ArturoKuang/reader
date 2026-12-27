/** What is drawn on the page for the reader's highlights, notes and words, and how a tap finds them again. */
import { HIGHLIGHT_OPACITY, HIGHLIGHT_PALETTE, type HighlightRecord, type LookupRecord, type NoteRecord, type PassageAnchor, type WordRecord } from "../contract/types";
import { ANCHOR_CONTEXT, locate, type TextSlice } from "../highlight/locate";
import type { NoteEcho } from "../shared/echoes";
import { readNote } from "../shared/noteText";
import { helpSize } from "../shared/passageHelp";
import { lettersOf, looseQuoteRange, readable } from "../shared/passageText";
import type { BookShelf } from "../shared/shelf";
import type { ViewerHighlight } from "./bridge";
import { lookupSentence } from "./dictionary";
import type { HelpPassage, SavedPassage } from "./help";

function mark(record: PassageAnchor & { id: string }, color: number): Omit<ViewerHighlight, "rects"> {
  const { id, quote, prefix, suffix, page, cfi, section } = record;
  return { id, color, hex: `#${HIGHLIGHT_PALETTE[color - 1] ?? HIGHLIGHT_PALETTE[0]!}`, opacity: HIGHLIGHT_OPACITY, quote, prefix, suffix, page, cfi, section };
}

/** A note with no highlight has its own yellow line. A note about the whole page has no words to mark. */
function standsAlone(note: NoteRecord, highlights: ReadonlySet<string>): boolean {
  return !highlights.has(note.id) && note.scope !== "page" && !!note.quote.trim();
}

export function viewerMarks({ highlights, notes, words = [] }: Pick<BookShelf, "highlights" | "notes" | "words">): ViewerHighlight[] {
  const colored = new Set(highlights.map((highlight) => highlight.id));
  const noted = new Set(notes.map((note) => note.id));
  return [
    ...highlights.map((highlight) => ({ ...mark(highlight, highlight.color), rects: highlight.rects, hasNote: noted.has(highlight.id) })),
    ...notes.filter((note) => standsAlone(note, colored)).map((note): ViewerHighlight => ({
      ...mark(note, 1), rects: [], look: helpSize(readable(note.quote)) === "argument" ? "dot" : "note",
    })),
    ...words.flatMap((word) => word.lookups.filter((lookup) => lookup.quote.trim()).map((lookup): ViewerHighlight => ({
      ...mark(lookup, 1), rects: [], look: "note",
    }))),
  ];
}

/** Where earlier notes come up again. The marks belong to those notes, so nothing here is saved. */
export function echoMarks(echoes: readonly NoteEcho[]): ViewerHighlight[] {
  return echoes.map(({ note, sentence: { slice, start, end } }) => ({
    ...mark({
      id: echoId(note), quote: slice.text.slice(start, end), page: slice.page, section: slice.section,
      prefix: slice.text.slice(Math.max(0, start - ANCHOR_CONTEXT), start), suffix: slice.text.slice(end, end + ANCHOR_CONTEXT),
    }, 1),
    rects: [], look: "echo",
  }));
}

export function echoId({ book, id }: { book: string; id: string }): string {
  return `echo ${book} ${id}`;
}

/** Only the marks that differ, so the page never repaints more than it must. */
export function changedMarks(before: BookShelf, after: BookShelf): { painted: ViewerHighlight[]; removed: string[] } {
  if (before.highlights === after.highlights && before.notes === after.notes && before.words === after.words) return { painted: [], removed: [] };
  const old = new Map(viewerMarks(before).map((item) => [item.id, JSON.stringify(item)]));
  const now = viewerMarks(after);
  const kept = new Set(now.map((item) => item.id));
  return {
    painted: now.filter((item) => old.get(item.id) !== JSON.stringify(item)),
    removed: [...old.keys()].filter((id) => !kept.has(id)),
  };
}

function sameWords(a: string, b: string): boolean {
  return lettersOf(a).units === lettersOf(b).units;
}

/** The same words in the same place. Another device may have broken the lines elsewhere. */
function samePlace(record: PassageAnchor, passage: HelpPassage): boolean {
  if (record.page !== passage.page || !sameWords(record.quote, passage.quote)) return false;
  if (record.cfi && record.cfi === passage.cfi) return true;
  const lead = lettersOf(record.prefix).units.slice(-24);
  return lettersOf(passage.before.slice(-200)).units.endsWith(lead);
}

function savedNote(note: NoteRecord | undefined): SavedPassage["note"] {
  if (!note) return undefined;
  const { question = "", words } = readNote(note.body);
  return { id: note.id, question, body: words };
}

function savedOn(highlight?: HighlightRecord, note?: NoteRecord): SavedPassage {
  return {
    ...(highlight ? { highlight: { id: highlight.id, color: highlight.color } } : {}),
    ...(note ? { note: savedNote(note) } : {}),
  };
}

/** What the reader has already saved on a selection. */
export function savedAt(shelf: BookShelf, passage: HelpPassage): SavedPassage {
  const highlight = shelf.highlights.find((item) => samePlace(item, passage));
  const colored = new Set(shelf.highlights.map((item) => item.id));
  const note = shelf.notes.find((item) => (highlight ? item.id === highlight.id : standsAlone(item, colored) && samePlace(item, passage)));
  return savedOn(highlight, note);
}

function keptWord(words: readonly WordRecord[], id: string): { word: WordRecord; lookup: LookupRecord } | null {
  for (const word of words) {
    const lookup = word.lookups.find((item) => item.id === id);
    if (lookup) return { word, lookup };
  }
  return null;
}

/** A saved highlight, note or word again, with the text around it so help can explain it. */
export function openSavedPassage(shelf: BookShelf, id: string, slices: readonly TextSlice[]): { passage: Omit<HelpPassage, "id">; saved: SavedPassage } | null {
  const highlight = shelf.highlights.find((item) => item.id === id);
  const note = shelf.notes.find((item) => item.id === id);
  const kept = highlight || note ? null : keptWord(shelf.words ?? [], id);
  const record = highlight ?? note ?? kept?.lookup;
  if (!record?.quote.trim()) return null;
  const { quote, prefix, suffix, page, cfi, section } = record;
  const place = find(record, slices);
  return {
    saved: kept ? { word: { id: kept.word.id, text: kept.word.word, meaning: kept.word.explanation?.trim() || kept.word.definition } } : savedOn(highlight, note),
    passage: {
      quote, page, cfi, section, rects: highlight?.rects ?? [],
      before: place ? place.slice.text.slice(Math.max(0, place.start - 4000), place.start) : prefix,
      after: place ? place.slice.text.slice(place.end, place.end + 4000) : suffix,
      sentence: lookupSentence(prefix, quote, suffix, slices),
      ...(place ? { offset: place.start, spineIndex: place.slice.spineIndex, markdownSection: place.slice.markdownSection } : {}),
    },
  };
}

function find(record: PassageAnchor, slices: readonly TextSlice[]): { slice: TextSlice; start: number; end: number } | null {
  const near = record.page === undefined ? slices : slices.filter((slice) => slice.page === record.page);
  const exact = locate(record.quote, record.prefix, record.suffix, near);
  if (exact) {
    const slice = near.find((item) => item.page === exact.page && item.spineIndex === exact.spineIndex && item.markdownSection === exact.markdownSection);
    if (slice) return { slice, start: exact.start, end: exact.end };
  }
  for (const slice of near) {
    const range = looseQuoteRange(record.quote, slice.text);
    if (range) return { slice, ...range };
  }
  return null;
}
