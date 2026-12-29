import { describe, expect, it } from "@jest/globals";
import { passageLocator } from "../shared/navigation";
import { backFrom, backLabel, homeRoute, homeTab, libraryRoute, notebookRoute, readerRoute, reviewBehind, reviewRoute, settingsRoute, wordsRoute } from "./navigation";
import type { LibraryBook } from "../library/catalog";

const book: LibraryBook = {
  id: "sha256:aa",
  title: "Book A",
  format: "pdf",
  fingerprint: "sha256:aa",
  sha256: "aa",
  size: 10,
  filename: "a.pdf",
  source: "sample",
  cached: true,
  waitingForSpace: false,
  highlightCount: 0,
  noteCount: 0,
  progress: null,
  lastReadAt: 0,
  testID: "library-pdf",
};

describe("v1 navigation", () => {
  it("jumps to an HTML passage from saved words, notes, and search", () => {
    const anchor = "mdloc(s=2,a=reader-html-2)";
    expect(passageLocator("html", undefined, anchor)).toEqual({ format: "markdown", anchor });
    expect(passageLocator("html", 1, "not-an-anchor")).toBeUndefined();
  });

  it("goes Library → Reader → Notebook and back, and can jump to a passage", () => {
    const reader = readerRoute(book, { highlightId: "h1", locator: { format: "pdf", page: 12 } });
    expect(reader).toEqual({
      name: "reader",
      book,
      jumpTo: { highlightId: "h1", locator: { format: "pdf", page: 12 } },
    });
    const notes = notebookRoute(book);
    expect(notes.name).toBe("notebook");
    expect(backFrom(notes)).toEqual({ name: "reader", book });
    expect(backFrom(reader)).toEqual(libraryRoute);
    expect(backFrom(libraryRoute)).toEqual(libraryRoute);
  });
});

describe("returning from a passage", () => {
  it("keeps one review alive through a source passage and its related screens", () => {
    const review = reviewRoute([book]);
    const source = readerRoute(book, { highlightId: "n1" }, review);
    const notebook = notebookRoute(book, review);
    const related = readerRoute({ ...book, title: "Book B" }, undefined, source);
    expect(backLabel(source.origin)).toBe("Back to review");
    for (const route of [review, source, notebook, related, settingsRoute([book], source)]) {
      expect(reviewBehind(route)).toBe(review);
    }
    expect(backFrom(source)).toBe(review);
    expect(backFrom(backFrom(notebook))).toBe(review);
    expect(backFrom(backFrom(related))).toBe(review);
    expect(backFrom(review)).toBe(libraryRoute);
    expect(reviewBehind(libraryRoute)).toBeUndefined();
    expect(reviewBehind(readerRoute(book, undefined, homeRoute("search")))).toBeUndefined();
  });

  it("returns to the search, including when visiting the notebook", () => {
    const search = homeRoute("search");
    const notebook = notebookRoute(book, search);
    const fromNote = readerRoute(book, { highlightId: "h1" }, notebook);
    expect(backFrom(fromNote)).toEqual(notebook);
    expect(backFrom(notebook)).toEqual(readerRoute(book, undefined, search));
    expect(backFrom(backFrom(notebook))).toEqual(search);
  });

  it("returns to the exact book, filter, sort and expanded rows of the word bank", () => {
    const words = {
      ...wordsRoute([book]),
      view: { query: "arc", filter: "learned", selectedBookId: book.id, sort: "page", expanded: new Set(["w_arc"]) },
    } as const;
    expect(backFrom(readerRoute(book, { locator: { format: "pdf", page: 7 } }, words))).toEqual(words);
  });

  it("goes from Notes and Search to the Library, and from the word bank to Notes", () => {
    expect(backFrom(homeRoute("notes"))).toEqual(libraryRoute);
    expect(backFrom(homeRoute("search"))).toEqual(libraryRoute);
    expect(backFrom(wordsRoute([book]))).toEqual(homeRoute("notes"));
    expect(homeTab(homeRoute("notes"))).toBe("notes");
    expect(homeTab(readerRoute(book))).toBeNull();
  });

  it("returns from a conflict review directly to its shelf", () => {
    expect(backFrom(notebookRoute(book, libraryRoute))).toEqual(libraryRoute);
  });

  it("returns to the book a related note or Settings was opened from", () => {
    const other = { ...book, id: "sha256:bb", fingerprint: "sha256:bb", title: "Book B" };
    const reading = readerRoute(book, undefined, homeRoute("search"));
    const note = readerRoute(other, { highlightId: "n1" }, reading);
    expect(backLabel(note.origin)).toBe("Back to Book A");
    expect(backFrom(note)).toEqual(reading);
    expect(backLabel(reading.origin)).toBe("Back to search");
    expect(backLabel()).toBe("Library");
    expect(backFrom(settingsRoute([book], reading))).toEqual(reading);
    expect(backFrom(settingsRoute([book]))).toEqual(libraryRoute);
  });
});
