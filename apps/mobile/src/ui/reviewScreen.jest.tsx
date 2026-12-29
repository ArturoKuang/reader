import { describe, expect, it, jest } from "@jest/globals";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { DAY_SECONDS, initialCard } from "../notebook/fsrs";
import { cardKey, saveCardMap } from "../notebook/learningStore";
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
    await fireEvent.press(screen.getByTestId("review-confidence-sure"));
    await fireEvent.changeText(screen.getByTestId("review-recall-input"), "Excess births create pressure.");
    await fireEvent.press(screen.getByTestId("review-reveal"));

    await waitFor(() => expect(screen.getByText("Your original note")).toBeTruthy());
    await fireEvent.press(screen.getByTestId("review-grade-good"));

    await waitFor(() => expect(screen.getByText("Nothing else due today")).toBeTruthy());
  });
});
