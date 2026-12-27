import { describe, expect, it } from "@jest/globals";
import type { HighlightRecord, NoteRecord, WordRecord } from "../contract/types";
import { emptyShelf, type BookShelf } from "../shared/shelf";
import { changedMarks, echoMarks, openSavedPassage, savedAt, viewerMarks } from "./viewerMarks";

const text = "Call me Ishmael. Some years ago, never mind how long precisely, I went to sea. It is a way I have.";
const highlight = (id: string, quote: string, prefix = ""): HighlightRecord =>
  ({ id, color: 2, page: 1, quote, prefix, suffix: "", section: "Page 1", rects: [[1, 2, 3, 4]], extras: {} });
const note = (id: string, quote: string, more: Partial<NoteRecord> = {}): NoteRecord =>
  ({ id, page: 1, quote, prefix: "", suffix: "", ai: false, scope: "passage", body: "Mine", extras: {}, ...more });
const shelf = (more: Partial<BookShelf>): BookShelf => ({ ...emptyShelf(), ...more });
const slices = [{ page: 1, section: "Page 1", text }];
const word: WordRecord = {
  id: "w_precisely", word: "precisely", definition: "Exactly.", explanation: "He will not say how long.", learned: false, extras: {},
  lookups: [{ id: "l_1", page: 1, quote: "precisely", prefix: "mind how long ", suffix: ", I went", sentence: text, date: "2026-01-01", extras: {} }],
};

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

  it("draws a line under a kept word, in every place it was kept", () => {
    const twice = { ...word, lookups: [...word.lookups, { ...word.lookups[0]!, id: "l_2", page: 4 }, { ...word.lookups[0]!, id: "l_3", quote: "" }] };
    expect(viewerMarks(shelf({ words: [twice] })).map(({ id, look, page }) => [id, look, page])).toEqual([["l_1", "note", 1], ["l_2", "note", 4]]);
    const kept = shelf({ words: [word] });
    expect(changedMarks(shelf({}), kept).painted.map((item) => item.id)).toEqual(["l_1"]);
    expect(changedMarks(kept, shelf({ words: [] })).removed).toEqual(["l_1"]);
  });

  it("marks the line where an earlier note comes up again", () => {
    const start = text.indexOf("Some years");
    const end = text.indexOf(" It is a way");
    const [mark] = echoMarks([{
      note: { id: "n_9", mark: "n_9", book: "sha256:other", bookTitle: "Other", path: "Other.pdf", quote: "", body: "The sea.", updated: "" },
      sentence: { slice: slices[0]!, start, end, text: text.slice(start, end), place: 1 },
    }]);
    expect(mark).toMatchObject({
      id: "echo sha256:other n_9", look: "echo", page: 1, prefix: "Call me Ishmael. ", suffix: " It is a way I have.",
      quote: "Some years ago, never mind how long precisely, I went to sea.",
    });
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
    expect(openSavedPassage(shelf({ words: [word] }), "l_1", slices)).toMatchObject({
      saved: { word: { id: "w_precisely", text: "precisely", meaning: "He will not say how long." } }, passage: { quote: "precisely", offset: text.indexOf("precisely") },
    });
    const opened = openSavedPassage(saved, "n1", slices)!;
    expect(opened.saved.note?.id).toBe("n1");
    expect(opened.passage.after.startsWith(" how long precisely")).toBe(true);
    expect(openSavedPassage(saved, "n2", slices)).toBeNull();
    expect(openSavedPassage(saved, "gone", slices)).toBeNull();
    expect(openSavedPassage(saved, "h1", [])?.passage).toMatchObject({ before: "Call me ", after: "" });
  });
});
