import { describe, expect, it, jest } from "@jest/globals";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { DAY_SECONDS, initialCard } from "../notebook/fsrs";
import { cardKey, loadCardMap, saveCardMap } from "../notebook/learningStore";
import { readShelf } from "../reader/shelfWrites";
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

describe("ReviewScreen", () => {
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
