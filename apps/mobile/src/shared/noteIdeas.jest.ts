import { describe, expect, it } from "@jest/globals";
import { booksIn, groupIdeas, inReadingOrder, REST_OF_IDEAS } from "./noteIdeas";
import type { EarlierNote } from "./relatedNotes";

const note = (id: string, book: string, body: string, more: Partial<EarlierNote> = {}): EarlierNote =>
  ({ id, mark: id, book, bookTitle: book, path: `${book}.pdf`, quote: "", body, updated: "", ...more });
const ids = (notes: readonly EarlierNote[]) => notes.map(({ id }) => id).sort();

// The same cases as `HomeTests.swift`.
describe("notes by idea", () => {
  it("brings notes from different books under the word they share", () => {
    const ideas = groupIdeas([
      note("1", "Origin", "Struggle here includes needing water.", { quote: "Two canine animals may be truly said to struggle with each other." }),
      note("2", "Population", "People struggle too once food runs short.", { quote: "The race of plants and animals shrinks under this law." }),
      note("3", "Origin", "Weather sets the ceiling.", { quote: "Climate plays an important part." }),
      note("4", "Growth", "Check the start date of a chart.", { quote: "Ask when the line begins." }),
    ]);
    expect(ideas[0]!.name).toBe("Struggle");
    expect(booksIn(ideas[0]!)).toBe(2);
    expect(ids(ideas[0]!.notes)).toEqual(["1", "2"]);
    expect(ideas[ideas.length - 1]!.name).toBe(REST_OF_IDEAS);
    expect(ideas.flatMap(({ notes }) => notes)).toHaveLength(4);
  });

  it("names an idea after a phrase its notes repeat", () => {
    const ideas = groupIdeas([note("1", "Origin", "Natural selection keeps what works."), note("2", "Origin", "So natural selection needs time.")]);
    expect(ideas.map(({ name }) => name)).toEqual(["Natural selection"]);
  });

  it("puts a connected note with its partner", () => {
    const struggle = note("1", "Origin", "Struggle includes needing water.");
    const ideas = groupIdeas([
      struggle, note("2", "Population", "People struggle once food runs short."),
      note("3", "Growth", "Compare with the bacteria graph.", { connections: [{ noteId: "1", book: "Origin", label: "Origin", path: "Origin.pdf" }] }),
    ]);
    expect(ideas.map(({ notes }) => ids(notes))).toEqual([["1", "2", "3"]]);
  });

  it("does not force unrelated notes together", () => {
    expect(groupIdeas([note("1", "A", "Bees dance."), note("2", "B", "Ships need ballast.")]).map(({ name }) => name)).toEqual([REST_OF_IDEAS]);
    expect(groupIdeas([])).toEqual([]);
  });
});

it("lists a book's notes in the order of the book", () => {
  const at = (id: string, more: Partial<EarlierNote>) => note(id, "A", id, more);
  expect(inReadingOrder([
    at("late", { cfi: "epubcfi(/6/12!/4/2,/1:0,/1:4)" }), at("next", { cfi: "epubcfi(/6/4!/4/2,/1:9,/1:12)" }), at("early", { cfi: "epubcfi(/6/4!/4/2,/1:3,/1:9)" }),
  ]).map(({ id }) => id)).toEqual(["early", "next", "late"]);
  expect(inReadingOrder([at("p9", { page: 9 }), at("p2", { page: 2 })]).map(({ id }) => id)).toEqual(["p2", "p9"]);
  expect(inReadingOrder([at("b", { cfi: "mdloc(s=2,a=x,o=40,e=50)" }), at("a", { cfi: "mdloc(s=2,a=x,o=7,e=9)" })]).map(({ id }) => id)).toEqual(["a", "b"]);
});
