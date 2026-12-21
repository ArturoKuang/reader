import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import type { ReactElement } from "react";
import { act, fireEvent, render, screen } from "@testing-library/react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import type { SearchEntry } from "../search/corpus";
import { SearchScreen } from "./SearchScreen";

const mockStore = new Map<string, string>();
jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: jest.fn(async (key: string) => mockStore.get(key) ?? null),
    setItem: jest.fn(async (key: string, value: string) => {
      mockStore.set(key, value);
    }),
  },
}));

const mockAnchor = { prefix: "", suffix: "" };
jest.mock("../reader/shelfWrites", () => ({
  readShelf: jest.fn(async (bookId: string) =>
    bookId === "fp-old"
      ? {
          lastColor: 1,
          highlights: [{ id: "h_old", color: 2, quote: "Attention is rare.", page: 3, rects: [], extras: {}, ...mockAnchor }],
          notes: [],
        }
      : {
          lastColor: 1,
          highlights: [
            { id: "h_a", color: 1, quote: "Where your attention goes, your reading follows.", page: 42, rects: [], extras: {}, ...mockAnchor },
            { id: "h_b", color: 3, quote: "Café society", page: 7, rects: [], extras: {}, ...mockAnchor },
          ],
          notes: [
            { id: "h_a", quote: "Where your attention goes", body: "Attention as a budget", ai: false, scope: "passage", extras: {}, page: 42, updated: "2026-12-01T10:00:00Z", ...mockAnchor },
          ],
        },
  ),
}));

jest.mock("./sync/SyncProvider", () => {
  const mockSync = {
    mergeShelf: (shelf: unknown) => shelf,
    recordsFor: (bookId: string) =>
      bookId === "fp-new"
        ? [
            { bookId, kind: "word", id: "w_attentive", deleted: false, payload: { word: "attentive", definition: "paying close attention" } },
            { bookId, kind: "lookup", id: "l_1", deleted: false, payload: { wordId: "w_attentive", date: "2026-12-02T00:00:00Z", page: 9, quote: "", prefix: "", suffix: "", sentence: "" } },
          ]
        : [],
  };
  return { useSync: () => mockSync };
});

function book(id: string, title: string, lastReadAt: number): LibraryBook {
  return {
    id,
    title,
    format: "pdf",
    fingerprint: `fp-${id}`,
    sha256: "ab".repeat(32),
    size: 1,
    filename: `${id}.pdf`,
    source: "synced",
    cached: true,
    waitingForSpace: false,
    highlightCount: 0,
    noteCount: 0,
    progress: null,
    lastReadAt,
  };
}

const books = [book("old", "Older Book", 100), book("new", "Newer Book", 200)];

function wrap(node: ReactElement) {
  return (
    <SafeAreaProvider
      initialMetrics={{ frame: { x: 0, y: 0, width: 390, height: 844 }, insets: { top: 47, left: 0, right: 0, bottom: 34 } }}
    >
      {node}
    </SafeAreaProvider>
  );
}

async function type(text: string) {
  await fireEvent.changeText(screen.getByTestId("search-input"), text);
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, 160));
  });
}

describe("SearchScreen", () => {
  beforeEach(() => {
    mockStore.clear();
  });

  it("groups matches by most recently read book and shows kind and page", async () => {
    await render(wrap(<SearchScreen books={books} onCancel={() => undefined} onOpen={() => undefined} />));
    expect(screen.getByTestId("search-input").props.autoFocus).toBe(true);
    expect(screen.getByTestId("search-input").props.placeholder).toBe("Search highlights, notes and words");
    await type("ATTENTION");
    const headers = screen.getAllByRole("header").map((node) => node.props.children);
    expect(headers).toEqual(["Search", "Newer Book", "Older Book"]);
    expect(screen.getByText("Highlight · p. 42")).toBeTruthy();
    expect(screen.getByText("Note · p. 42")).toBeTruthy();
    expect(screen.getByText("Word")).toBeTruthy();
    expect(screen.getByTestId("search-filter-all")).toHaveTextContent("All 4");
    expect(screen.getByTestId("search-filter-word")).toHaveTextContent("Words 1");
    expect(screen.getByTestId("search-result-highlight-h_a").props.accessibilityLabel).toBe(
      "Highlight, Where your attention goes, your reading follows., Newer Book, page 42",
    );
  });

  it("filters by kind and keeps empty chips tappable", async () => {
    await render(wrap(<SearchScreen books={books} onCancel={() => undefined} onOpen={() => undefined} />));
    await type("cafe");
    expect(screen.getByTestId("search-filter-note")).toHaveTextContent("Notes 0");
    await fireEvent.press(screen.getByTestId("search-filter-note"));
    expect(screen.getByTestId("search-empty")).toHaveTextContent("No notes match “cafe”.");
    await fireEvent.press(screen.getByTestId("search-filter-highlight"));
    expect(screen.getByTestId("search-result-highlight-h_b")).toBeTruthy();
  });

  it("explains what search covers when nothing matches", async () => {
    await render(wrap(<SearchScreen books={books} onCancel={() => undefined} onOpen={() => undefined} />));
    await type("zebra");
    expect(screen.getByTestId("search-empty")).toHaveTextContent(
      "Nothing matches “zebra”. Search looks in your highlights, notes and saved words, not the full text of books.",
    );
  });

  it("opens a result at its passage and remembers the search", async () => {
    const onOpen = jest.fn<(book: LibraryBook, entry: SearchEntry) => void>();
    await render(wrap(<SearchScreen books={books} onCancel={() => undefined} onOpen={onOpen} />));
    await type("rare");
    await fireEvent.press(screen.getByTestId("search-result-highlight-h_old"));
    expect(onOpen).toHaveBeenCalledTimes(1);
    expect(onOpen.mock.calls[0]![0].id).toBe("old");
    expect(onOpen.mock.calls[0]![1].jumpTo).toEqual({ highlightId: "h_old", locator: { format: "pdf", page: 3 } });
    await type("attentive");
    await fireEvent.press(screen.getByTestId("search-result-word-w_attentive"));
    expect(onOpen.mock.calls[1]![1].jumpTo).toEqual({ locator: { format: "pdf", page: 9 } });
    expect(JSON.parse(mockStore.get("reader.search.recent")!)).toEqual(["attentive", "rare"]);
  });

  it("uses a saved word as a search term without navigating away", async () => {
    const onOpen = jest.fn();
    await render(wrap(<SearchScreen books={books} onCancel={() => undefined} onOpen={onOpen} />));
    await fireEvent.press(await screen.findByLabelText("Search for attentive"));
    expect(screen.getByTestId("search-input").props.value).toBe("attentive");
    expect(screen.getByTestId("search-result-word-w_attentive")).toBeTruthy();
    expect(onOpen).not.toHaveBeenCalled();
  });

  it("shows recent searches before typing and cancels", async () => {
    mockStore.set("reader.search.recent", JSON.stringify(["rare"]));
    const onCancel = jest.fn();
    await render(wrap(<SearchScreen books={books} onCancel={onCancel} onOpen={() => undefined} />));
    await fireEvent.press(await screen.findByText("rare"));
    expect(screen.getByTestId("search-result-highlight-h_old")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("search-cancel"));
    expect(onCancel).toHaveBeenCalled();
  });
});
