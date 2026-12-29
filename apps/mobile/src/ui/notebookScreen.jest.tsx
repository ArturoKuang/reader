import { describe, expect, it, jest } from "@jest/globals";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { fireEvent, render, screen, waitFor, within } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { initialCard } from "../notebook/fsrs";
import { buildReviewLists, cardKey } from "../notebook/learningStore";
import * as Speech from "expo-speech";
import { WordsBrowserScreen } from "./WordsBrowserScreen";
import { NotebookScreen } from "./NotebookScreen";
import { BookNotesSheet } from "./reader/BookNotesSheet";

jest.mock("expo-speech", () => ({
  getAvailableVoicesAsync: jest.fn(async () => [{ name: "Voice" }]),
  speak: jest.fn(),
  stop: jest.fn(async () => undefined),
}));

jest.mock("@react-native-async-storage/async-storage", () => {
  const word = {
    id: "w_stone", word: "stone", pronunciation: "/stəʊn/", partOfSpeech: "noun",
    definition: "A piece of rock.", learned: false, explanation: "A pebble on the beach.",
    lookups: [3, 7].map((page) => ({
      id: "l_" + page, page, sentence: "He picked up a stone.",
      quote: "stone", prefix: "", suffix: "", date: "2026-02-03T12:00:00Z", extras: {},
    })),
    extras: {},
  };
  const pdfShelf = JSON.stringify({
    lastColor: 1,
    words: [word],
    highlights: [
      {
        id: "h1",
        color: 1,
        quote: "Call me Ishmael.",
        prefix: "",
        suffix: "",
        page: 12,
        rects: [],
        extras: {},
      },
    ],
    notes: [
      {
        id: "h1",
        quote: "Call me Ishmael.",
        prefix: "",
        suffix: "",
        page: 12,
        ai: false,
        scope: "passage",
        body: "The narrator.",
        extras: {},
      },
    ],
  });
  const epubShelf = JSON.stringify({
    lastColor: 2,
    words: [{
      ...word, definition: "A unit of weight.", explanation: "Fourteen pounds.", learned: true,
      lookups: [{ ...word.lookups[0], id: "l_weight", page: undefined, cfi: "epubcfi(/6/4!/4,/1:0,/1:22)", sentence: "A stone heavier." }],
    }],
    highlights: [
      {
        id: "h2",
        color: 2,
        quote: "driving off the spleen",
        prefix: "",
        suffix: "",
        cfi: "epubcfi(/6/4!/4,/1:0,/1:22)",
        section: "Chapter 2",
        rects: [],
        extras: {},
      },
    ],
    notes: [],
  });
  return {
    __esModule: true,
    default: {
      getItem: jest.fn(async (key: string) => key === "reader.learning.v1" ? null : (key.includes("fp-epub") ? epubShelf : pdfShelf)),
      setItem: jest.fn(async () => undefined),
    },
  };
});

jest.mock("./sync/SyncProvider", () => ({
  useSync: () => null,
}));

const book: LibraryBook = {
  id: "fp",
  title: "Book A",
  format: "pdf",
  fingerprint: "fp",
  sha256: "aa",
  size: 1,
  filename: "a.pdf",
  source: "sample",
  cached: true,
  waitingForSpace: false,
  highlightCount: 1,
  noteCount: 1,
  progress: null,
  lastReadAt: 0,
};

const epubBook: LibraryBook = {
  ...book,
  id: "fp-epub",
  title: "Book B",
  format: "epub",
  fingerprint: "fp-epub",
  filename: "b.epub",
  noteCount: 0,
};

function wrap(node: ReactElement) {
  return (
    <SafeAreaProvider
      initialMetrics={{
        frame: { x: 0, y: 0, width: 390, height: 844 },
        insets: { top: 47, left: 0, right: 0, bottom: 34 },
      }}
    >
      {node}
    </SafeAreaProvider>
  );
}

describe("notebook rows", () => {
  it("keeps both destinations outside the scrolling list of saved notes", async () => {
    const onNotebook = jest.fn();
    const onAllNotes = jest.fn();
    const onOpen = jest.fn();
    const notes = Array.from({ length: 18 }, (_, i) => ({
      id: String(i), mark: String(i), book: "fp", bookTitle: "Book A", path: "a.pdf",
      quote: "Call me Ishmael.", body: "The narrator.", updated: "", page: i + 1,
    }));
    await render(wrap(<BookNotesSheet notes={notes} onOpen={onOpen} onNotebook={onNotebook}
      onAllNotes={onAllNotes} onWrite={() => undefined} onClose={() => undefined} />));
    const list = within(await screen.findByTestId("notes-sheet-content"));
    expect(list.getByTestId("reader-note-17")).toBeTruthy();
    expect(list.queryByTestId("reader-notebook")).toBeNull();
    expect(list.queryByTestId("reader-all-notes")).toBeNull();
    await fireEvent.press(screen.getByRole("button", { name: /Notebook, highlights/ }));
    await fireEvent.press(screen.getByRole("button", { name: "All notes across books" }));
    expect(onNotebook).toHaveBeenCalledTimes(1);
    expect(onAllNotes).toHaveBeenCalledTimes(1);
    expect(onOpen).not.toHaveBeenCalled();
  });

  it("keeps a review action attached to the right entry and announces its state", async () => {
    const jump = jest.fn();
    await render(wrap(<NotebookScreen book={book} onBack={() => undefined} onJump={jump} />));
    await screen.findByText("The narrator.");
    await fireEvent.press(screen.getByTestId("notebook-tab-notes"));
    const action = screen.getByRole("button", { name: "Bring back in 3 days, note, The narrator.", selected: false });
    await fireEvent.press(action);
    expect(await screen.findByRole("button", { name: "In review · Take out, note, The narrator.", selected: true })).toBeTruthy();
    await fireEvent.press(screen.getByTestId("notebook-tab-words"));
    expect(screen.getByRole("button", { name: "Bring back in 3 days, word, stone", selected: false })).toBeTruthy();
    expect(jump).not.toHaveBeenCalled();
  });

  it("shows the same enrolled notes and words as the Library when a book carries a schedule", async () => {
    const read = jest.mocked(AsyncStorage.getItem);
    const original = read.getMockImplementation()!;
    const shelf = JSON.parse((await original("fp"))!);
    const fsrs = { stability: 2, difficulty: 3, last: 100, due: 200, turn: 6 };
    shelf.notes[0].extras.fsrs = { ...fsrs, kind: "note" };
    shelf.words[0].extras.fsrs = { ...fsrs, kind: "word" };
    read.mockImplementation(async (key) => key === "reader.learning.v1" ? null : JSON.stringify(shelf));
    try {
      const { due } = await buildReviewLists([{ book, notes: shelf.notes, words: shelf.words }], 300);
      expect(due.map((item) => item.card.id)).toEqual(["h1", "w_stone"]);
      await render(wrap(<NotebookScreen book={book} onBack={() => undefined} onJump={() => undefined} />));
      await screen.findByText("The narrator.");
      for (const [tab, id] of [["notes", "note-h1"], ["words", "word-w_stone"]]) {
        await fireEvent.press(screen.getByTestId(`notebook-tab-${tab}`));
        const action = screen.getByTestId(`notebook-review-${id}`);
        expect(action).toHaveTextContent(/In review/);
        expect(action).toBeSelected();
      }
    } finally {
      read.mockImplementation(original);
    }
  });

  it("pauses only this book on this device without resetting a grade or writing the shelf", async () => {
    const read = jest.mocked(AsyncStorage.getItem);
    const write = jest.mocked(AsyncStorage.setItem);
    const original = read.getMockImplementation()!;
    const save = write.getMockImplementation()!;
    const shelf = JSON.parse((await original("fp"))!);
    const extra = { stability: 2, difficulty: 3, last: 100, due: 200, turn: 6 };
    shelf.words[0].extras.fsrs = { ...extra, kind: "word" };
    const key = cardKey(book.fingerprint, "w_stone");
    const local = { ...initialCard("w_stone", "word", 100), turn: 7, dueAt: 220 };
    const first = { [key]: local, "other::w_stone": local, future: { unknown: 4 } };
    let stored = JSON.stringify(first);
    const source = { book, notes: shelf.notes, words: shelf.words };
    const other = { ...source, book: { ...book, fingerprint: "other" } };
    const list = () => buildReviewLists([source, other], 300);
    read.mockImplementation(async (k) => k === "reader.learning.v1" ? stored : JSON.stringify(shelf));
    write.mockClear();
    write.mockImplementation(async (k, value) => { stored = value; });
    try {
      const open = async () => {
        const app = await render(wrap(<NotebookScreen book={book} onBack={() => undefined} onJump={() => undefined} />));
        await screen.findByText("The narrator.");
        await fireEvent.press(screen.getByTestId("notebook-tab-words"));
        return app;
      };
      const firstOpen = await open();
      expect((await list()).due).toHaveLength(2);
      write.mockRejectedValueOnce(new Error("disk full"));
      await fireEvent.press(screen.getByText(/Pause here/));
      expect(await screen.findByRole("alert")).toHaveTextContent(/save/);
      expect(JSON.parse(stored)).toEqual(first);
      await fireEvent.press(screen.getByText(/Pause here/));
      expect(await screen.findByText(/Resume review/)).toBeTruthy();
      expect((await list()).scheduled.map((i) => i.key)).toEqual(["other::w_stone"]);
      await firstOpen.unmount();
      await open();
      await fireEvent.press(screen.getByText(/Resume review/));
      expect(await screen.findByText(/Pause here/)).toBeTruthy();
      expect(JSON.parse(stored)).toEqual(first);
      expect((await list()).due.find((i) => i.key === key)?.card).toEqual(local);
      await fireEvent.press(screen.getByText(/Pause here/));
      await screen.findByText(/Resume review/);
      shelf.words[0].extras.fsrs.turn = 8;
      expect((await list()).scheduled.map((i) => i.key)).toEqual(["other::w_stone"]);
      await fireEvent.press(screen.getByText(/Resume review/));
      await screen.findByText(/Pause here/);
      expect((await list()).due.find((i) => i.key === key)?.card.turn).toBe(8);
      expect(write.mock.calls.every(([k]) => k === "reader.learning.v1")).toBe(true);
    } finally {
      read.mockImplementation(original);
      write.mockImplementation(save);
    }
  });

  it("keeps notebook entries available while a review history read is retried", async () => {
    const read = jest.mocked(AsyncStorage.getItem);
    const original = read.getMockImplementation()!;
    const write = jest.mocked(AsyncStorage.setItem);
    write.mockClear();
    const cards = { [cardKey(book.fingerprint, "h1")]: initialCard("h1", "note", 100) };
    read.mockImplementation(async (key) => key === "reader.learning.v1" ? "{broken" : original(key));
    try {
      await render(wrap(<NotebookScreen book={book} onBack={() => undefined} onJump={() => undefined} />));
      await screen.findByText("The narrator.");
      await fireEvent.press(screen.getByTestId("notebook-tab-notes"));
      expect(screen.getByRole("alert")).toHaveTextContent(/open your review/);
      expect(screen.getByText("The narrator.")).toBeTruthy();
      expect(screen.queryByTestId("notebook-review-note-h1")).toBeNull();
      read.mockImplementation(async (key) => key === "reader.learning.v1" ? JSON.stringify(cards) : original(key));
      await fireEvent.press(screen.getByText("Try again"));
      expect(await screen.findByText(/Take out/)).toBeTruthy();
      expect(write).not.toHaveBeenCalled();
      write.mockRejectedValueOnce(new Error("disk full"));
      await fireEvent.press(screen.getByTestId("notebook-review-note-h1"));
      expect(await screen.findByRole("alert")).toHaveTextContent(/save/);
      expect(screen.getByText(/Take out/)).toBeTruthy();
      await fireEvent.press(screen.getByTestId("notebook-review-note-h1"));
      expect(await screen.findByText(/Bring back/)).toBeTruthy();
      expect(screen.queryByRole("alert")).toBeNull();
      expect(write).toHaveBeenLastCalledWith("reader.learning.v1", "{}");
    } finally {
      read.mockImplementation(original);
    }
  });

  it("renders the note body without a Note: prefix and jumps with structured PDF locator", async () => {
    const onJump = jest.fn();
    await render(wrap(<NotebookScreen book={book} onBack={() => undefined} onJump={onJump} />));
    await waitFor(() => expect(screen.getByText("The narrator.")).toBeTruthy());
    expect(screen.queryByText("Note: The narrator.")).toBeNull();

    await fireEvent.press(screen.getByTestId("notebook-item-h1"));
    expect(onJump).toHaveBeenCalledWith({
      highlightId: "h1",
      locator: { format: "pdf", page: 12 },
    }, expect.objectContaining({ tab: "highlights", query: "" }));

    await fireEvent.press(screen.getByTestId("notebook-tab-notes"));
    expect(screen.getByText("The narrator.")).toBeTruthy();
    expect(screen.queryByText(/Note: /)).toBeNull();
    expect(screen.queryByText("Call me Ishmael.")).toBeNull();
    await fireEvent.press(screen.getByTestId("notebook-show-passages"));
    expect(screen.getByText("Call me Ishmael.")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("notebook-item-h1"));
    expect(onJump).toHaveBeenLastCalledWith(
      { highlightId: "h1", locator: { format: "pdf", page: 12 } },
      expect.objectContaining({ tab: "notes", showPassages: true }),
    );
  });

  it("jumps with structured EPUB CFI locator when tapping an EPUB highlight", async () => {
    const onJump = jest.fn();
    await render(wrap(<NotebookScreen book={epubBook} onBack={() => undefined} onJump={onJump} />));
    await waitFor(() => expect(screen.getByText("driving off the spleen")).toBeTruthy());

    await fireEvent.press(screen.getByTestId("notebook-item-h2"));
    expect(onJump).toHaveBeenCalledWith({
      highlightId: "h2",
      locator: { format: "epub", cfi: "epubcfi(/6/4!/4,/1:0,/1:22)" },
    }, expect.objectContaining({ tab: "highlights", query: "" }));
  });
});

describe("word bubbles", () => {
  it("keeps word details inline, reads on request, and jumps only when a passage is chosen", async () => {
    const onJump = jest.fn();
    await render(wrap(<NotebookScreen book={book} onBack={() => undefined} onJump={onJump} />));
    await fireEvent.press(screen.getByTestId("notebook-tab-words"));
    await fireEvent.changeText(screen.getByTestId("notebook-search"), "pebble");
    const row = await screen.findByTestId("notebook-item-w_stone");
    expect(screen.queryByText("A pebble on the beach.")).toBeNull();
    await fireEvent.press(row);
    expect(onJump).not.toHaveBeenCalled();
    expect(screen.getByText("A pebble on the beach.")).toBeTruthy();
    expect(screen.getByTestId("word-source-l_3")).toBeTruthy();
    expect(Speech.speak).not.toHaveBeenCalled();
    await fireEvent.press(screen.getByLabelText("Hear stone"));
    expect(Speech.speak).toHaveBeenCalledWith("stone", expect.anything());
    await fireEvent.press(screen.getByLabelText("Stop pronunciation"));
    expect(Speech.stop).toHaveBeenCalled();
    await fireEvent.scroll(screen.getByTestId("notebook-list"), { nativeEvent: { contentOffset: { x: 0, y: 180 } } });
    await fireEvent.press(screen.getByTestId("word-source-l_7"));
    expect(onJump).toHaveBeenCalledWith({ locator: { format: "pdf", page: 7 } },
      expect.objectContaining({ tab: "words", query: "pebble", scrollY: 180, expanded: new Set(["w_stone"]) }));
    await fireEvent.press(screen.getByLabelText("Close stone"));
    expect(screen.queryByTestId("word-source-l_7")).toBeNull();
    expect(screen.getByTestId("notebook-item-w_stone")).toBeTruthy();
  });

  it("keeps book and sort options together and remembers the scope on a passage jump", async () => {
    const onJumpToBook = jest.fn();
    await render(wrap(<WordsBrowserScreen books={[book, epubBook]} onBack={() => undefined} onJumpToBook={onJumpToBook} />));
    await screen.findByText("A piece of rock.");
    expect(screen.queryByTestId("words-sort-alpha")).toBeNull();
    await fireEvent.press(screen.getByTestId("words-filter-sort"));
    await fireEvent.press(screen.getByTestId("words-sort-alpha"));
    await fireEvent.press(screen.getByTestId("words-book-fp"));
    expect(screen.queryByTestId("words-sort-alpha")).toBeNull();
    expect(screen.queryByText("A unit of weight.")).toBeNull();
    await fireEvent.press(screen.getByTestId("words-expand-w_stone"));
    await fireEvent.press(screen.getByTestId("word-source-l_3"));
    expect(onJumpToBook).toHaveBeenCalledWith(book,
      { locator: { format: "pdf", page: 3 } },
      expect.objectContaining({ sort: "alpha", selectedBookId: "fp" }));
    await fireEvent.press(screen.getByTestId("words-clear-book"));
    expect(screen.getByText("A unit of weight.")).toBeTruthy();
  });

  it("keeps identical word IDs attached to their own book when filtering the word bank", async () => {
    const onJumpToBook = jest.fn();
    await render(wrap(<WordsBrowserScreen books={[book, epubBook]} onBack={() => undefined} onJumpToBook={onJumpToBook} />));
    await screen.findByText("A piece of rock.");
    await fireEvent.press(screen.getByTestId("words-filter-learned"));
    expect(screen.queryByText("A piece of rock.")).toBeNull();
    await fireEvent.press(screen.getByTestId("words-expand-w_stone"));
    expect(screen.getByText("Fourteen pounds.")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("word-source-l_weight"));
    expect(onJumpToBook).toHaveBeenCalledWith(epubBook,
      { locator: { format: "epub", cfi: "epubcfi(/6/4!/4,/1:0,/1:22)" } },
      expect.objectContaining({ filter: "learned", expanded: new Set(["fp-epub:w_stone"]) }));
    await fireEvent.press(screen.getByTestId("words-toggle-learned-w_stone"));
    await waitFor(() => expect(screen.getByTestId("words-empty")).toBeTruthy());
    await fireEvent.press(screen.getByTestId("words-filter-all"));
    expect(screen.getByText("Mark learned")).toBeTruthy();
  });
});
