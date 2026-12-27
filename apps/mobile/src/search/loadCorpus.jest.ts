import { expect, it } from "@jest/globals";
import type { LibraryBook } from "../library/catalog";
import { emptyShelf, type BookShelf } from "../shared/shelf";
import { loadEarlierNotes } from "./loadCorpus";

it("reads every book's notes, with what other devices sent", async () => {
  const books = ["Darwin", "Malthus"].map((title) => ({ title, fingerprint: `sha256:${title}` }) as LibraryBook);
  const note = (id: string, body: string): BookShelf["notes"][number] =>
    ({ id, page: 1, quote: "a check", prefix: "", suffix: "", ai: false, scope: "passage", body, extras: {} });
  const notes = await loadEarlierNotes(books, {
    readShelf: async (id) => ({ ...emptyShelf(), notes: id === "sha256:Darwin" ? [note("n1", "Mine")] : [] }),
    mergeShelf: (shelf, id) => (id === "sha256:Malthus" ? { ...shelf, notes: [note("n2", "From the Mac"), note("n3", " ")] } : shelf),
  });
  expect(notes.map(({ id, bookTitle, body }) => [id, bookTitle, body])).toEqual([["n1", "Darwin", "Mine"], ["n2", "Malthus", "From the Mac"]]);
});
