import { describe, expect, it } from "@jest/globals";
import { passageLocator } from "../shared/navigation";
import { backFrom, libraryRoute, notebookRoute, readerRoute } from "./navigation";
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
