import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen } from "@testing-library/react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import type { EarlierNote } from "../shared/relatedNotes";
import { NotesScreen } from "./NotesScreen";

const mockNote = (id: string, body: string, page: number) => ({
  id, quote: `Line ${id}`, prefix: "", suffix: "", page, body, ai: false, scope: "passage", extras: {}, updated: `2026-12-0${page}T10:00:00Z`,
});
const mockShelves: Record<string, unknown[]> = {};
jest.mock("../reader/shelfWrites", () => ({
  readShelf: async (book: string) => ({ lastColor: 1, highlights: [], notes: mockShelves[book] ?? [] }),
}));
jest.mock("./sync/SyncProvider", () => ({ useSync: () => null }));

const book = (id: string, title: string): LibraryBook => ({
  id, title, format: "pdf", fingerprint: `fp-${id}`, sha256: id, size: 1, filename: `${id}.pdf`, source: "synced", cached: true,
  waitingForSpace: false, highlightCount: 0, noteCount: 0, progress: null, lastReadAt: 0,
});
const books = [book("sea", "The Sea"), book("sky", "The Sky")];
const onOpen = jest.fn<(note: EarlierNote) => void>();

async function show() {
  await render(
    <SafeAreaProvider initialMetrics={{ frame: { x: 0, y: 0, width: 390, height: 844 }, insets: { top: 47, left: 0, right: 0, bottom: 34 } }}>
      <NotesScreen books={books} active onOpen={onOpen} onOpenWords={() => undefined} />
    </SafeAreaProvider>,
  );
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 20)); });
}

const headings = () => screen.getAllByRole("header").map((node) => node.props.children);

describe("NotesScreen", () => {
  beforeEach(() => {
    for (const key of Object.keys(mockShelves)) delete mockShelves[key];
    onOpen.mockClear();
  });

  it("says what will gather here", async () => {
    await show();
    expect(screen.getByTestId("notes-empty")).toBeTruthy();
    expect(screen.queryByTestId("notes-by-idea")).toBeNull();
  });

  it("puts notes about one idea together across books, or in reading order by book", async () => {
    mockShelves["fp-sea"] = [mockNote("s2", "Gravity pulls the tides twice a day", 2), mockNote("s1", "Packing list for the harbour", 1)];
    mockShelves["fp-sky"] = [mockNote("k1", "Gravity holds the moon in its orbit", 1)];
    await show();
    expect(headings()).toEqual(["Notes", "Gravity", "Everything else"]);
    expect(screen.getByText("2 books")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("notes-by-book"));
    expect(headings()).toEqual(["Notes", "The Sea", "The Sky"]);
    expect(screen.getAllByTestId(/^notes-card-/).map((node) => node.props.testID)).toEqual(["notes-card-s1", "notes-card-s2", "notes-card-k1"]);
  });

  it("does not call a few unrelated notes everything else", async () => {
    mockShelves["fp-sea"] = [mockNote("s1", "Packing list for the harbour", 1)];
    await show();
    expect(headings()).toEqual(["Notes"]);
    expect(screen.getByTestId("notes-card-s1")).toBeTruthy();
  });

  it("opens a note to read first, and its book from there", async () => {
    mockShelves["fp-sea"] = [mockNote("s1", "Packing list for the harbour", 1)];
    await show();
    await fireEvent.press(screen.getByTestId("notes-card-s1"));
    expect(onOpen).not.toHaveBeenCalled();
    await fireEvent.press(await screen.findByTestId("note-peek-open"));
    expect(onOpen.mock.calls[0]![0]).toMatchObject({ id: "s1", book: "fp-sea" });
  });
});
