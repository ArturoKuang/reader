import { describe, expect, it } from "@jest/globals";
import type { HighlightRecord, NoteRecord } from "../contract/types";
import { emptyShelf, type BookShelf } from "../shared/shelf";
import { changedMarks, openSavedPassage, savedAt, viewerMarks } from "./viewerMarks";

const text = "Call me Ishmael. Some years ago, never mind how long precisely, I went to sea. It is a way I have.";
const highlight = (id: string, quote: string, prefix = ""): HighlightRecord =>
  ({ id, color: 2, page: 1, quote, prefix, suffix: "", section: "Page 1", rects: [[1, 2, 3, 4]], extras: {} });
const note = (id: string, quote: string, more: Partial<NoteRecord> = {}): NoteRecord =>
  ({ id, page: 1, quote, prefix: "", suffix: "", ai: false, scope: "passage", body: "Mine", extras: {}, ...more });
const shelf = (more: Partial<BookShelf>): BookShelf => ({ ...emptyShelf(), ...more });
const slices = [{ page: 1, section: "Page 1", text }];

describe("marks on the page", () => {
  it("draws a highlight, a line under a note, and a dot beside an argument", () => {
    const marks = viewerMarks(shelf({
      highlights: [highlight("h1", "Ishmael"), highlight("h2", "precisely")],
      notes: [note("h1", "Ishmael"), note("n1", "went to sea"), note("n2", text), note("n3", "", { scope: "page" }), note("n4", "a page", { scope: "page" })],
    }));
    expect(marks.map(({ id, hasNote, look }) => ({ id, hasNote, look }))).toEqual([
      { id: "h1", hasNote: true, look: undefined }, { id: "h2", hasNote: false, look: undefined },
      { id: "n1", hasNote: undefined, look: "note" }, { id: "n2", hasNote: undefined, look: "dot" },
    ]);
    expect(marks[0]!.hex).toMatch(/^#/);
  });

  it("repaints only what changed", () => {
    const before = shelf({ highlights: [highlight("h1", "Ishmael"), highlight("h2", "precisely")], notes: [note("n1", "went to sea")] });
    expect(changedMarks(before, { ...before, words: [] })).toEqual({ painted: [], removed: [] });
    const after = { ...before, highlights: [{ ...before.highlights[0]!, color: 4 }, before.highlights[1]!], notes: [note("h2", "precisely")] };
    const { painted, removed } = changedMarks(before, after);
    expect(painted.map((item) => item.id)).toEqual(["h1", "h2"]);
    expect(removed).toEqual(["n1"]);
  });
});

describe("what is already saved on a passage", () => {
  const passage = { id: "s", quote: "never\nmind", before: "Call me Ishmael. Some years ago, ", after: " how long", sentence: "", rects: [], page: 1 };

  it("knows the same words in the same place, however their lines break", () => {
    const saved = shelf({ highlights: [highlight("h1", "never mind", "years ago, ")], notes: [note("h1", "never mind", { body: "**Why?**\n\nPride." })] });
    expect(savedAt(saved, passage)).toEqual({ highlight: { id: "h1", color: 2 }, note: { id: "h1", question: "Why?", body: "Pride." } });
    expect(savedAt(saved, { ...passage, page: 2 })).toEqual({});
    expect(savedAt(saved, { ...passage, before: "and again " })).toEqual({});
    expect(savedAt(shelf({ notes: [note("n1", "never mind")] }), passage)).toEqual({ note: { id: "n1", question: "", body: "Mine" } });
  });

  it("finds a note of its own on words that are highlighted elsewhere", () => {
    const saved = shelf({ highlights: [highlight("h1", "never mind", "and again ")], notes: [note("n1", "never mind", { prefix: "years ago, " })] });
    expect(savedAt(saved, passage)).toEqual({ note: { id: "n1", question: "", body: "Mine" } });
  });

  it("opens a saved highlight or note with the text around it", () => {
    const saved = shelf({ highlights: [highlight("h1", "Ishmael", "Call me ")], notes: [note("n1", "never\nmind"), note("n2", " ")] });
    expect(openSavedPassage(saved, "h1", slices)).toMatchObject({
      saved: { highlight: { id: "h1", color: 2 } }, passage: { before: "Call me ", offset: 8, page: 1, sentence: "Call me Ishmael" },
    });
    const opened = openSavedPassage(saved, "n1", slices)!;
    expect(opened.saved.note?.id).toBe("n1");
    expect(opened.passage.after.startsWith(" how long precisely")).toBe(true);
    expect(openSavedPassage(saved, "n2", slices)).toBeNull();
    expect(openSavedPassage(saved, "gone", slices)).toBeNull();
    expect(openSavedPassage(saved, "h1", [])?.passage).toMatchObject({ before: "Call me ", after: "" });
  });
});
