import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import type { ReactElement } from "react";
import { fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import type { JumpTo } from "../shared/navigation";
import type { TextSlice } from "../shared/passageText";
import type { EarlierNote } from "../shared/relatedNotes";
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

const mockTexts = new Map<string, TextSlice[]>();
jest.mock("../reader/bookText", () => ({
  coverUri: () => undefined,
  readBookText: async (sha256: string) => mockTexts.get(sha256) ?? null,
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
    sha256: `sha-${id}`,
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

const onCancel = jest.fn();
const onOpen = jest.fn<(book: LibraryBook, jumpTo?: JumpTo) => void>();
const onOpenNote = jest.fn<(note: EarlierNote) => void>();

function show() {
  return render(wrap(<SearchScreen books={books} active onCancel={onCancel} onOpen={onOpen} onOpenNote={onOpenNote} />));
}

async function type(text: string) {
  await fireEvent.changeText(screen.getByTestId("search-input"), text);
  await waitFor(() => expect(screen.queryByTestId("search-spinner")).toBeNull(), { timeout: 4000 });
}

describe("SearchScreen", () => {
  beforeEach(() => {
    mockStore.clear();
    mockTexts.clear();
    jest.clearAllMocks();
  });

  it("finds the reader's notes and kept words, and what they marked in books not opened here", async () => {
    await show();
    await type("ATTENTION");
    expect(screen.getAllByRole("header").map((node) => node.props.children)).toEqual(["Search", "Your notes", "In your books"]);
    expect(screen.getByTestId("search-note-h_a")).toHaveTextContent(/Attention as a budget/);
    expect(screen.getByText("Where your attention goes, your reading follows.")).toBeTruthy();
    expect(screen.getByText("Attention is rare.")).toBeTruthy();
    expect(screen.getByTestId("search-scope")).toHaveTextContent(/2 books have not been opened here/);
    await fireEvent.press(screen.getByTestId("search-note-h_a"));
    expect(onOpenNote.mock.calls[0]![0]).toMatchObject({ book: "fp-new", mark: "h_a" });
  });

  it("finds a line in the text of a book, opens it there, and remembers the search", async () => {
    const text = "The stone falls. Every orbit is a fall that misses the ground.";
    mockTexts.set("sha-old", [{ page: 4, text }]);
    await show();
    await type("orbit");
    expect(screen.getByTestId("search-line-0")).toHaveTextContent(/Every orbit is a fall that misses the ground\.Older Book/);
    expect(screen.getByTestId("search-scope")).toHaveTextContent(/One book has not been opened/);
    await fireEvent.press(screen.getByTestId("search-line-0"));
    const [opened, jumpTo] = onOpen.mock.calls[0]!;
    expect(opened.id).toBe("old");
    expect(jumpTo!.line).toMatchObject({ page: 4 });
    expect(text.slice(jumpTo!.line!.start, jumpTo!.line!.end)).toContain("orbit");
    expect(JSON.parse(mockStore.get("reader.search.recent")!)).toEqual(["orbit"]);
  });

  it("finds a book by its title", async () => {
    await show();
    await type("newer");
    await fireEvent.press(screen.getByTestId("search-book-new"));
    expect(onOpen.mock.calls[0]![0].id).toBe("new");
    expect(onOpen.mock.calls[0]![1]).toBeUndefined();
  });

  it("says when nothing matches", async () => {
    await show();
    await type("zebra");
    expect(screen.getByTestId("search-empty")).toHaveTextContent("Nothing matches “zebra.”");
  });

  it("shows recent searches before typing and cancels", async () => {
    mockStore.set("reader.search.recent", JSON.stringify(["rare"]));
    await show();
    await fireEvent.press(await screen.findByText("rare"));
    expect(screen.getByTestId("search-input").props.value).toBe("rare");
    await fireEvent.press(screen.getByTestId("search-cancel"));
    expect(onCancel).toHaveBeenCalled();
    expect(screen.getByTestId("search-input").props.value).toBe("");
  });
});
