import { describe, expect, it } from "@jest/globals";
import type { LibraryBook } from "../library/catalog";
import type { EarlierNote } from "../shared/relatedNotes";
import { rememberSearch, searchBooks, searchMarked, searchNotes, searchText } from "./librarySearch";

const origin = { title: "On the Origin of Species", fingerprint: "sha256:a" } as LibraryBook;
const note = (id: string, body: string, more: Partial<EarlierNote> = {}): EarlierNote =>
  ({ id, mark: id, book: "a", bookTitle: "A", path: "A.pdf", quote: "", body, updated: "", ...more });

// The same cases as `HomeTests.swift`.
describe("one search", () => {
  it("finds notes with the words in any order, the reader's own words first", () => {
    const notes = [note("quote", "Compare later.", { quote: "The struggle for life.", updated: "2" }), note("own", "Life is a struggle.", { updated: "1" }), note("other", "Bees.")];
    expect(searchNotes("struggle life", notes).map(({ id }) => id)).toEqual(["own", "quote"]);
    expect(searchNotes("  ", notes)).toEqual([]);
  });

  it("finds a line broken across a printed page", () => {
    const lines = "It is the doctrine of Malthus applied with mani-\nfold force to the whole animal and vegetable\nkingdoms. In this case there can be no artificial\nincrease of food.";
    const found = searchText("manifold FORCE to the whole", origin, [
      { page: 1, text: "Nothing here." }, { page: 2, text: lines.replaceAll("\n", " "), lines },
    ]);
    expect(found).toEqual([{
      book: origin, exact: true, before: "It is the doctrine of Malthus applied with ", match: "manifold force to the whole", after: " animal and vegetable kingdoms.",
      jumpTo: { line: { page: 2, start: 0, end: lines.indexOf(" In this case") } },
    }]);
  });

  it("puts the exact phrase before scattered words", () => {
    const text = "Food was short and the supply ran out. The food supply was low.";
    expect(searchText("food supply", origin, [{ spineIndex: 3, text }]).map(({ exact }) => exact)).toEqual([true, false]);
    expect(searchText("food supply", origin, [{ spineIndex: 3, text }], 1).map(({ match }) => match)).toEqual(["food supply"]);
  });

  it("cuts a long sentence around the match", () => {
    const text = `${"many small words go by ".repeat(8)}then ballast ${"and yet more words go by ".repeat(10)}end.`;
    const [line] = searchText("ballast", origin, [{ markdownSection: 1, text }]);
    expect(line!.match).toBe("ballast");
    expect(line!.before.startsWith("…") && line!.after.endsWith("…")).toBe(true);
    expect(line!.before.length + line!.after.length).toBeLessThan(180);
  });

  it("finds marked passages and titles, whatever the accents", () => {
    const jumpTo = { highlightId: "h_1" };
    expect(searchMarked("cafe", [{ book: origin, quote: "A Café\nsociety", jumpTo }])).toEqual([{ book: origin, before: "A ", match: "Café", after: " society", exact: true, jumpTo }]);
    expect(searchBooks("species origin", [origin])).toEqual([origin]);
    expect(searchBooks("bees", [origin])).toEqual([]);
  });

  it("remembers the last five searches", () => {
    expect(rememberSearch(["b", "Curve"], " curve ")).toEqual(["curve", "b"]);
    expect(rememberSearch(["1", "2", "3", "4", "5"], "6")).toEqual(["6", "1", "2", "3", "4"]);
    expect(rememberSearch(["a"], "  ")).toEqual(["a"]);
  });
});
