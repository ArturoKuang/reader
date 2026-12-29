import { describe, expect, it, jest } from "@jest/globals";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { DAY_SECONDS, initialCard } from "../notebook/fsrs";
import { cardKey, enrollInReview, loadCardMap, saveCardMap, setReviewPaused } from "../notebook/learningStore";
import { readShelf } from "../reader/shelfWrites";
import { loadReviewListsForBooks } from "./loadReviewLists";
import { ReviewScreen } from "./ReviewScreen";
import { ThemeProvider } from "./ThemeProvider";

jest.mock("./sync/SyncProvider", () => ({
  useSync: () => null,
}));
jest.mock("../reader/shelfWrites", () => ({
  readShelf: jest.fn(),
}));
jest.mock("@react-native-async-storage/async-storage", () => {
  const store = new Map<string, string>();
  return {
    __esModule: true,
    default: {
      getItem: jest.fn(async (key: string) => store.get(key) ?? null),
      setItem: jest.fn(async (key: string, value: string) => {
        store.set(key, value);
      }),
      clear: jest.fn(async () => {
        store.clear();
      }),
    },
  };
});

const BOOK: LibraryBook = {
  id: "sha256:abc",
  fingerprint: "sha256:abc",
  sha256: "abc",
  title: "Darwin",
  filename: "darwin.pdf",
  format: "pdf",
  source: "sample",
  cached: true,
  size: 100,
  highlightCount: 0,
  noteCount: 1,
  progress: null,
  waitingForSpace: false,
  lastReadAt: 0,
};

function wrap(node: ReactElement) {
  return (
    <SafeAreaProvider
      initialMetrics={{
        frame: { x: 0, y: 0, width: 390, height: 844 },
        insets: { top: 47, left: 0, right: 0, bottom: 34 },
      }}
    >
      <ThemeProvider>{node}</ThemeProvider>
    </SafeAreaProvider>
  );
}

describe("Loading the review list", () => {
  it("reads shelves in bounded groups without changing the schedule or due order", async () => {
    await AsyncStorage.clear();
    const now = 1_780_000_000;
    const books = Array.from({ length: 110 }, (_, i) => ({
      ...BOOK, id: "book-" + i, fingerprint: "sha256:" + i, title: "Book " + i,
    }));
    const note = {
      id: "n1", quote: "A moving stone.", body: "It travels sideways.",
      prefix: "", suffix: "", page: 1, ai: false, scope: "passage" as const, extras: {},
    };
    const card = initialCard(note.id, "note", now - 5 * DAY_SECONDS);
    await saveCardMap(Object.fromEntries(books.map((book) => [cardKey(book.fingerprint, note.id), card])));
    let release!: () => void;
    const first = new Promise<void>((resolve) => { release = resolve; });
    const read = jest.mocked(readShelf).mockClear().mockImplementation(async (id) => {
      if (id === books[0].fingerprint) await first;
      return { lastColor: 1, highlights: [], notes: [note] };
    });
    const pending = loadReviewListsForBooks(books, null, now);
    const started = read.mock.calls.length;
    release();
    const { scheduled, due } = await pending;
    expect(started).toBeGreaterThan(1);
    expect(started).toBeLessThan(books.length);
    expect(read).toHaveBeenCalledTimes(books.length);
    expect(scheduled.map((item) => item.book)).toEqual(books);
    expect(due.map((item) => item.key)).toEqual(books.map((book) => cardKey(book.fingerprint, note.id)).sort());
  });
});

describe("ReviewScreen", () => {
  async function beginAnswer() {
    await AsyncStorage.clear();
    const note = {
      id: "n1", quote: "A moving stone.", body: "It travels sideways.",
      prefix: "", suffix: "", page: 1, ai: false, scope: "passage" as const, extras: {},
    };
    const shelf = { lastColor: 1, highlights: [], notes: [note] };
    jest.mocked(readShelf).mockResolvedValue(shelf);
    const key = cardKey(BOOK.fingerprint, note.id);
    const card = initialCard(note.id, "note", Date.now() / 1_000 - 5 * DAY_SECONDS);
    await saveCardMap({ [key]: card });
    const page = () => wrap(<ReviewScreen books={[BOOK]} onBack={() => undefined} onOpenSource={() => undefined} />);
    const tree = await render(page());
    await fireEvent.changeText(await screen.findByTestId("review-recall-input"), "It keeps falling.");
    await fireEvent.press(screen.getByTestId("review-confidence-shaky"));
    return { key, card, note, shelf, refresh: () => tree.rerender(page()) };
  }

  it.each(["removed", "paused", "graded", "edited", "deleted"])(
    "does not grade the old answer after the source was %s while away", async (change) => {
      const { key, card, note, shelf } = await beginAnswer();
      await fireEvent.press(screen.getByText(/View source line/));
      if (change === "removed") await saveCardMap({});
      if (change === "paused") await setReviewPaused(key, true);
      if (change === "graded") await saveCardMap({ [key]: { ...card, turn: card.turn + 1, dueAt: Date.now() / 1_000 + DAY_SECONDS } });
      if (change === "edited") jest.mocked(readShelf).mockResolvedValue({
        ...shelf, notes: [{ ...note, body: "New observation." }],
      });
      if (change === "deleted") jest.mocked(readShelf).mockResolvedValue({ ...shelf, notes: [] });
      const before = await AsyncStorage.getItem("reader.learning.v1");
      const write = jest.mocked(AsyncStorage.setItem);
      write.mockClear();
      await fireEvent.press(screen.getByTestId("review-reveal"));
      await fireEvent.press(screen.getByTestId("review-grade-good"));
      expect(write).not.toHaveBeenCalled();
      expect(await screen.findByRole("alert")).toHaveTextContent(/changed/);
      expect(screen.getByText("It keeps falling.")).toBeTruthy();
      expect(screen.queryByTestId("review-grade-good")).toBeNull();
      expect(screen.queryByLabelText("Finish later")).toBeNull();
      expect(await AsyncStorage.getItem("reader.learning.v1")).toBe(before);
      await fireEvent.press(screen.getByText("Reload review"));
      if (change === "edited") {
        expect(await screen.findByTestId("review-recall-input")).toHaveDisplayValue("");
        await fireEvent.press(screen.getByTestId("review-reveal"));
        expect(await screen.findByText("New observation.")).toBeTruthy();
      } else {
        expect(await screen.findByText("Nothing else due today")).toBeTruthy();
      }
      expect(write).not.toHaveBeenCalled();
    },
  );

  it("keeps a draft on its own question when another due item arrives", async () => {
    const { key, card, note, shelf, refresh } = await beginAnswer();
    const other = { ...note, id: "n2", quote: "A tree.", body: "Oak." };
    jest.mocked(readShelf).mockResolvedValue({ ...shelf, notes: [other, note] });
    const second = { ...card, id: other.id, dueAt: card.dueAt - DAY_SECONDS };
    await saveCardMap({ [key]: card, [cardKey(BOOK.fingerprint, other.id)]: second });
    await refresh();
    expect(screen.getByText(/A moving stone/)).toBeTruthy();
    await fireEvent.press(screen.getByTestId("review-reveal"));
    expect(screen.getByText("It travels sideways.")).toBeTruthy();
    expect(screen.getByText("It keeps falling.")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("review-grade-good"));
    expect(await screen.findByText(/A tree\./)).toBeTruthy();
    expect((await loadCardMap())[key]).toMatchObject({ turn: 1, lastGrade: 3, lastConfidence: "Shaky" });
    expect(screen.getByTestId("review-recall-input").props.value).toBe("");
  });

  it("records only the first grade while a save is pending", async () => {
    const { key } = await beginAnswer();
    await fireEvent.press(screen.getByTestId("review-reveal"));
    const write = jest.mocked(AsyncStorage.setItem);
    const save = write.getMockImplementation()!;
    let finish!: () => void;
    const waiting = new Promise<void>((resolve) => { finish = resolve; });
    write.mockClear();
    write.mockImplementationOnce(async (name, value) => {
      await waiting;
      return save(name, value);
    });
    await fireEvent.press(screen.getByTestId("review-grade-good"));
    await fireEvent.press(screen.getByTestId("review-grade-easy"));
    await act(async () => { finish(); });
    expect(await screen.findByText("Nothing else due today")).toBeTruthy();
    expect(write).toHaveBeenCalledTimes(1);
    expect((await loadCardMap())[key]).toMatchObject({ lastGrade: 3, turn: 1 });
  });

  it("keeps an enrollment from another screen while a grade write finishes", async () => {
    const { key } = await beginAnswer();
    await fireEvent.press(screen.getByTestId("review-reveal"));
    const write = jest.mocked(AsyncStorage.setItem);
    const save = write.getMockImplementation()!;
    let finish!: () => void;
    const waiting = new Promise<void>((resolve) => { finish = resolve; });
    write.mockClear();
    write.mockImplementationOnce(async (k, value) => {
      await waiting;
      return save(k, value);
    });
    await fireEvent.press(screen.getByTestId("review-grade-good"));
    await waitFor(() => expect(write).toHaveBeenCalledTimes(1));
    const other = enrollInReview("other", "n1", "note");
    await act(async () => {
      finish();
      await other;
    });
    expect(await screen.findByText("Nothing else due today")).toBeTruthy();
    const cards = await loadCardMap();
    expect(cards[key]).toMatchObject({ turn: 1, lastGrade: 3 });
    expect(cards[cardKey("other", "n1")]).toMatchObject({ turn: 0 });
  });

  it("leaves a new grade in place if the reader tries to defer an older recovery", async () => {
    const { key, card } = await beginAnswer();
    await fireEvent.press(screen.getByTestId("review-reveal"));
    await fireEvent.press(screen.getByTestId("review-grade-forgot"));
    const leave = await screen.findByText("Leave for tomorrow");
    const latest = { ...card, turn: 4, dueAt: Date.now() / 1_000 + DAY_SECONDS };
    await saveCardMap({ [key]: latest });
    await fireEvent.press(leave);
    expect(await screen.findByRole("alert")).toHaveTextContent(/changed/);
    expect((await loadCardMap())[key]).toEqual(latest);
  });

  it.each(["read", "write", "shelf"])("keeps the answer and all schedules if the %s fails, then lets the reader try again", async (step) => {
    const { key, card } = await beginAnswer();
    const other = { ...card, id: "n_other" };
    const otherKey = cardKey(BOOK.fingerprint, other.id);
    await saveCardMap({ [key]: card, [otherKey]: other });
    await fireEvent.press(screen.getByTestId("review-reveal"));
    if (step === "shelf") jest.mocked(readShelf).mockRejectedValueOnce(new Error("shelf unavailable"));
    else if (step === "read") jest.mocked(AsyncStorage.getItem).mockRejectedValueOnce(new Error("unavailable"));
    else jest.mocked(AsyncStorage.setItem).mockRejectedValueOnce(new Error("disk full"));
    await fireEvent.press(screen.getByTestId("review-grade-good"));
    expect(await screen.findByRole("alert")).toHaveTextContent(/save/i);
    expect(screen.getByText("It keeps falling.")).toBeTruthy();
    expect(await loadCardMap()).toEqual({ [key]: card, [otherKey]: other });
    await fireEvent.press(screen.getByTestId("review-grade-good"));
    expect(await screen.findByText("Nothing else due today")).toBeTruthy();
    expect(screen.queryByRole("alert")).toBeNull();
    const stored = await loadCardMap();
    expect(stored[key]).toMatchObject({ lastGrade: 3, turn: 1, lastConfidence: "Shaky" });
    expect(stored[otherKey]).toEqual(other);
  });

  it.each(["shelf", "history"])("retries a failed %s refresh without grading twice", async (where) => {
    const { key } = await beginAnswer();
    await fireEvent.press(screen.getByTestId("review-reveal"));
    if (where === "shelf") {
      const read = jest.mocked(readShelf);
      read.mockImplementationOnce(read.getMockImplementation()!).mockRejectedValueOnce(new Error("shelf unavailable"));
    } else {
      const read = jest.mocked(AsyncStorage.getItem);
      read.mockImplementationOnce(read.getMockImplementation()!).mockRejectedValueOnce(new Error("history unavailable"));
    }
    const write = jest.mocked(AsyncStorage.setItem);
    write.mockClear();
    await fireEvent.press(screen.getByTestId("review-grade-good"));
    expect(await screen.findByRole("alert")).toHaveTextContent(/open your review/);
    expect(screen.queryByText("Nothing else due today")).toBeNull();
    expect(screen.queryByTestId("review-grade-good")).toBeNull();
    await fireEvent.press(screen.getByText("Try again"));
    expect(await screen.findByText("Nothing else due today")).toBeTruthy();
    expect(write).toHaveBeenCalledTimes(1);
    expect((await loadCardMap())[key]).toMatchObject({ turn: 1, lastGrade: 3, lastConfidence: "Shaky" });
  });

  it("uses the lookup that contains the word for the question, reveal and source", async () => {
    await AsyncStorage.clear();
    const sentence = "Throw it, then throw it farther.";
    const lookup = { id: "l_other", quote: "toss", sentence: "He tossed a ball.", page: 2, prefix: "", suffix: "", date: "", extras: {} };
    jest.mocked(readShelf).mockResolvedValue({
      lastColor: 1, highlights: [], notes: [],
      words: [{
        id: "w_throw", word: "throw", definition: "A throw sends a ball through the air.", learned: false, extras: {},
        lookups: [lookup, { ...lookup, id: "l_match", quote: "throw", page: 5, sentence }],
      }],
    });
    const key = cardKey(BOOK.fingerprint, "w_throw");
    const before = initialCard("w_throw", "word", Date.now() / 1_000 - 5 * DAY_SECONDS);
    await saveCardMap({ [key]: before });
    const open = jest.fn();
    await render(wrap(<ReviewScreen books={[BOOK]} onBack={() => undefined} onOpenSource={open} />));
    expect(await screen.findByText("________ it, then ________ it farther.")).toBeTruthy();
    expect(screen.getByLabelText("blank it, then blank it farther.")).toBeTruthy();
    expect(screen.getByLabelText("Your meaning: A blank sends a ball through the air.")).toBeTruthy();
    expect(screen.getByLabelText("Type the missing word")).toBeTruthy();
    expect(screen.queryByText(/\bthrow\b/i)).toBeNull();
    await fireEvent.press(screen.getByText(/View source line/));
    expect(open).toHaveBeenCalledWith(BOOK, { highlightId: "l_match", sourceOnly: true, locator: { format: "pdf", page: 5 } });
    await fireEvent.press(screen.getByTestId("review-check-word"));
    expect(await screen.findByTestId("review-word-answer")).toHaveTextContent("throw");
    expect(screen.getByText(sentence)).toBeTruthy();
    expect(screen.getByText("A throw sends a ball through the air.")).toBeTruthy();
    expect((await loadCardMap())[key]).toEqual(before);
    jest.mocked(readShelf).mockResolvedValue({
      lastColor: 1, highlights: [], notes: [],
      words: [{
        id: "w_throw", word: "throw", definition: "A throw sends a ball through the air.", learned: false, extras: {},
        lookups: [{ ...lookup, id: "l_match", quote: "throw", sentence: "Throw the rope." }],
      }],
    });
    await fireEvent.press(screen.getByTestId("review-grade-good"));
    expect(await screen.findByRole("alert")).toHaveTextContent(/changed/);
    expect((await loadCardMap())[key]).toEqual(before);
  });

  it("offers a reveal without guessing or grading when a word has no usable hint", async () => {
    await AsyncStorage.clear();
    jest.mocked(readShelf).mockResolvedValue({
      lastColor: 1, highlights: [], notes: [],
      words: [{ id: "w_tide", word: "tide", definition: "No dictionary entry.", learned: false, extras: {}, lookups: [] }],
    });
    const key = cardKey(BOOK.fingerprint, "w_tide");
    const before = initialCard("w_tide", "word", Date.now() / 1_000 - 5 * DAY_SECONDS);
    await saveCardMap({ [key]: before });
    const open = jest.fn();
    await render(wrap(<ReviewScreen books={[BOOK]} onBack={() => undefined} onOpenSource={open} />));
    expect(await screen.findByText("Show word")).toBeTruthy();
    expect(screen.queryByTestId("review-cloze-input")).toBeNull();
    expect(screen.queryByText(/No dictionary entry|View source line|tide/)).toBeNull();
    await fireEvent.press(screen.getByText(/Open book/));
    expect(open).toHaveBeenCalledWith(BOOK);
    await fireEvent.press(screen.getByTestId("review-reveal"));
    expect(await screen.findByTestId("review-word-answer")).toHaveTextContent("tide");
    expect(screen.getByTestId("review-grade-good")).toBeTruthy();
    expect((await loadCardMap())[key]).toEqual(before);
  });

  it("reviews an offline word in its sentence and restores its schedule after a near miss", async () => {
    await AsyncStorage.clear();
    const mockReadShelf = readShelf as jest.MockedFunction<typeof readShelf>;
    const sentence = "The birds vary in colour.";
    const cfi = "epubcfi(/6/2!/4/1:6)";
    mockReadShelf.mockResolvedValue({
      lastColor: 1, highlights: [], notes: [],
      words: [{
        id: "w_vary", word: "vary", definition: "Differ", learned: false, extras: {},
        lookups: [{
          id: "l_1", quote: "vary", prefix: "The birds ", suffix: " in colour.",
          sentence, cfi, date: "2026-01-01", extras: {},
        }],
      }],
    });
    const book = { ...BOOK, format: "epub" as const };
    const key = cardKey(book.fingerprint, "w_vary");
    const before = initialCard("w_vary", "word", Date.now() / 1_000 - 5 * DAY_SECONDS);
    await saveCardMap({ [key]: before });
    const open = jest.fn();
    await render(wrap(<ReviewScreen books={[book]} onBack={() => undefined} onOpenSource={open} />));
    await waitFor(() => expect(screen.getByText("The birds ________ in colour.")).toBeTruthy());
    expect(screen.queryByText(sentence)).toBeNull();
    await fireEvent.press(screen.getByText(/View source line/));
    expect(open).toHaveBeenCalledWith(book, { highlightId: "l_1", sourceOnly: true, locator: { format: "epub", cfi } });
    await fireEvent.changeText(screen.getByTestId("review-cloze-input"), "differ");
    await fireEvent.press(screen.getByTestId("review-check-word"));
    await waitFor(() => expect(screen.getByTestId("review-override-same")).toBeTruthy());
    expect((await loadCardMap())[key]).toMatchObject({ lastGrade: 1, retry: true });
    expect(screen.getByText(sentence)).toBeTruthy();
    await fireEvent.press(screen.getByTestId("review-override-same"));
    await waitFor(() => expect(screen.getByTestId("review-grade-good")).toBeTruthy());
    expect((await loadCardMap())[key]).toEqual(before);
    await fireEvent.press(screen.getByTestId("review-grade-good"));
    await waitFor(() => expect(screen.getByText("Nothing else due today")).toBeTruthy());
    expect((await loadCardMap())[key]).toMatchObject({ lastGrade: 3, retry: false, turn: 1 });
  });

  it("shows due note, reveals, grades, and reaches finished state", async () => {
    await AsyncStorage.clear();
    const mockReadShelf = readShelf as jest.MockedFunction<typeof readShelf>;
    mockReadShelf.mockResolvedValue({
      lastColor: 1,
      highlights: [],
      notes: [
        {
          id: "n1",
          quote: "More offspring are born than can survive.",
          prefix: "",
          suffix: "",
          page: 2,
          ai: false,
          scope: "passage",
          body: "Selection needs excess births plus heritable variation.",
          extras: {},
        },
      ],
    });
    const card = initialCard("n1", "note", Date.now() / 1_000 - 4 * DAY_SECONDS);
    await saveCardMap({ [cardKey(BOOK.fingerprint, "n1")]: card });

    await render(wrap(<ReviewScreen books={[BOOK]} onBack={() => undefined} onOpenSource={() => undefined} />));

    await waitFor(() => expect(screen.getByText("From your notes")).toBeTruthy());
    expect(screen.getByText(/More offspring are born than can survive/)).toBeTruthy();
    expect(screen.queryByText(/Selection needs excess births/)).toBeNull();
    await fireEvent.changeText(screen.getByTestId("review-recall-input"), "Excess births create pressure.");
    await fireEvent.press(screen.getByTestId("review-confidence-sure"));
    expect(screen.getByRole("button", { name: "Sure", selected: true })).toBeTruthy();
    await fireEvent.press(screen.getByTestId("review-reveal"));

    await waitFor(() => expect(screen.getByText("Your original note")).toBeTruthy());
    expect(screen.getByText("Excess births create pressure.")).toBeTruthy();
    expect(screen.getByText(/Selection needs excess births/)).toBeTruthy();
    expect(screen.getByText(/You chose “Sure”/)).toBeTruthy();
    await fireEvent.press(screen.getByTestId("review-grade-good"));

    await waitFor(() => expect(screen.getByText("Nothing else due today")).toBeTruthy());
    expect((await loadCardMap())[cardKey(BOOK.fingerprint, "n1")]).toMatchObject({
      lastGrade: 3, lastConfidence: "Sure", turn: 1,
    });
  });

  it.each([
    ["  Why are there so many offspring?  ", "A line in the book", "Why are there so many offspring?"],
    ["  ", "A line in the book", "“A line in the book”"],
    ["", "", "What do you remember about this note?"],
  ])("uses the best available cue for question %j and quote %j", async (question, quote, cue) => {
    await AsyncStorage.clear();
    jest.mocked(readShelf).mockResolvedValue({
      lastColor: 1, highlights: [],
      notes: [{
        id: "n2", quote, prefix: "", suffix: "", page: 3, ai: false, scope: quote ? "passage" : "page",
        body: "A thought to remember", extras: { question },
      }],
    });
    const key = cardKey(BOOK.fingerprint, "n2");
    const before = initialCard("n2", "note", Date.now() / 1_000 - 4 * DAY_SECONDS);
    await saveCardMap({ [key]: before });
    const open = jest.fn();
    await render(wrap(<ReviewScreen books={[BOOK]} onBack={() => undefined} onOpenSource={open} />));
    await waitFor(() => expect(screen.getByText(cue)).toBeTruthy());
    expect(screen.queryByText("A thought to remember")).toBeNull();
    if (question.trim()) expect(screen.queryByText(/A line in the book/)).toBeNull();
    await fireEvent.press(screen.getByText(/View source line/));
    expect(open).toHaveBeenCalledWith(BOOK, { highlightId: "n2", sourceOnly: true, locator: { format: "pdf", page: 3 } });
    expect((await loadCardMap())[key]).toEqual(before);
  });
});
