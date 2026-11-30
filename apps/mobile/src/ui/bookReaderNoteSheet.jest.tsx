import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { AppState, BackHandler } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { HighlightRecord, NoteRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { parseShelf, serializeShelf, shelfKey, type BookShelf } from "../reader/shelf";
import { BookReader, UNDO_REMOVE_MS } from "./BookReader";

const injectedScripts: string[] = [];
let webOnMessage: ((event: { nativeEvent: { data: string } }) => void) | null = null;
const mockStorage = new Map<string, string>();
// When true, each AsyncStorage.setItem waits until the test releases it (simulates a slow disk).
let mockHoldWrites = false;
const mockHeldWrites: (() => void)[] = [];
let backHandlers: (() => boolean)[] = [];
let appStateHandlers: ((state: string) => void)[] = [];

interface SyncCall {
  op: "putHighlight" | "putNote" | "deleteHighlight" | "deleteNote";
  id: string;
  body?: string;
}
const mockSyncCalls: SyncCall[] = [];
const mockSync = {
  status: {
    state: "synced",
    pendingCount: 0,
    conflictCount: 0,
    pausedBookIds: [],
    lastSyncedAt: null,
  },
  isPaired: true,
  mergeShelf: (shelf: BookShelf) => shelf,
  ensureBook: async () => undefined,
  openBook: async () => null,
  updatePosition: () => undefined,
  putHighlight: async (_bookId: string, highlight: HighlightRecord) => {
    mockSyncCalls.push({ op: "putHighlight", id: highlight.id });
  },
  putNote: async (_bookId: string, note: NoteRecord) => {
    mockSyncCalls.push({ op: "putNote", id: note.id, body: note.body });
  },
  deleteHighlight: async (_bookId: string, id: string) => {
    mockSyncCalls.push({ op: "deleteHighlight", id });
  },
  deleteNote: async (_bookId: string, id: string) => {
    mockSyncCalls.push({ op: "deleteNote", id });
  },
};

jest.mock("react-native-webview", () => {
  const React = jest.requireActual<typeof import("react")>("react");
  const { View } = jest.requireActual<typeof import("react-native")>("react-native");
  const MockWebView = React.forwardRef(function MockWebView(
    props: { testID?: string; onMessage?: (event: { nativeEvent: { data: string } }) => void },
    ref: React.ForwardedRef<{ injectJavaScript: (script: string) => void }>,
  ) {
    webOnMessage = props.onMessage ?? null;
    React.useImperativeHandle(ref, () => ({
      injectJavaScript: (script: string) => {
        injectedScripts.push(script);
      },
    }));
    return React.createElement(View, { testID: props.testID });
  });
  return { __esModule: true, default: MockWebView };
});

jest.mock("expo-crypto", () => ({
  getRandomBytes: (count: number) => new Uint8Array(count).fill(7),
}));

jest.mock("expo-file-system", () => ({
  File: class MockFile {
    async text() {
      return "/* worker */";
    }
  },
}));

jest.mock("../reader/installViewer", () => ({
  viewerRoot: async () => ({ uri: "file:///mock/viewer/" }),
}));

jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: async (key: string) => mockStorage.get(key) ?? null,
    setItem: async (key: string, value: string) => {
      if (mockHoldWrites) await new Promise<void>((resolve) => mockHeldWrites.push(resolve));
      mockStorage.set(key, value);
    },
  },
}));

jest.mock("../sync/SyncProvider", () => ({
  useSync: () => mockSync,
}));

const book: LibraryBook = {
  id: "library-pdf",
  title: "Moby-Dick (Sample)",
  format: "pdf",
  fingerprint: "sha256:sample",
  sha256: "aa".repeat(32),
  size: 1024,
  filename: "ishmael.pdf",
  source: "sample",
  cached: true,
  waitingForSpace: false,
  highlightCount: 0,
  noteCount: 0,
  progress: null,
  lastReadAt: 0,
};

function highlight(id: string, quote: string, prefix: string): HighlightRecord {
  return { id, color: 1, page: 1, quote, prefix, suffix: "", section: "Page 1", rects: [], extras: {} };
}

const first = highlight("h_first", "Ishmael", "Call me ");
const second = highlight("h_second", "whale", "the white ");
const savedNote: NoteRecord = {
  id: "h_first",
  page: 1,
  quote: "Ishmael",
  prefix: "Call me ",
  suffix: "",
  section: "Page 1",
  created: "2026-11-01T00:00:00.000Z",
  ai: false,
  scope: "passage",
  body: "Narrator",
  extras: {},
};

function seed(shelf: Partial<BookShelf>) {
  mockStorage.set(
    shelfKey(book.fingerprint),
    serializeShelf({ lastColor: 1, highlights: [first, second], notes: [], ...shelf }),
  );
}

function stored(): BookShelf {
  return parseShelf(mockStorage.get(shelfKey(book.fingerprint)) ?? null);
}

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

async function viewer(message: object) {
  await act(async () => {
    webOnMessage?.({ nativeEvent: { data: JSON.stringify(message) } });
  });
}

async function openReader() {
  const rendered = await render(
    wrap(
      <BookReader
        book={book}
        loadBase64={async () => "JVBERi0xLjQK"}
        onBack={() => undefined}
        onOpenNotebook={() => undefined}
      />,
    ),
  );
  await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
  await viewer({ type: "corpus", slices: [{ page: 1, section: "Page 1", text: "Call me Ishmael. the white whale" }] });
  return rendered;
}

async function openHighlight(id: string) {
  await viewer({ type: "open-highlight", id });
  await waitFor(() => expect(screen.getByTestId("highlight-sheet")).toBeTruthy());
}

async function typeNote(text: string) {
  await act(async () => {
    fireEvent.changeText(screen.getByTestId("highlight-note-input"), text);
  });
}

/** Releases held storage writes one at a time, newest first, until none are left. */
async function releaseWrites() {
  mockHoldWrites = false;
  for (let round = 0; round < 50; round += 1) {
    await settle();
    const next = mockHeldWrites.pop();
    if (!next) {
      await settle();
      if (mockHeldWrites.length === 0) return;
      continue;
    }
    await act(async () => {
      next();
    });
  }
}

async function settle() {
  await act(async () => {
    await new Promise((resolve) => setImmediate(resolve));
  });
}

describe("BookReader note sheet keeps drafts and offers Undo", () => {
  beforeEach(() => {
    injectedScripts.length = 0;
    mockSyncCalls.length = 0;
    mockStorage.clear();
    mockHoldWrites = false;
    mockHeldWrites.length = 0;
    webOnMessage = null;
    backHandlers = [];
    appStateHandlers = [];
    jest.spyOn(BackHandler, "addEventListener").mockImplementation((_event, handler) => {
      backHandlers.push(handler as () => boolean);
      return {
        remove: () => {
          backHandlers = backHandlers.filter((item) => item !== handler);
        },
      };
    });
    jest.spyOn(AppState, "addEventListener").mockImplementation((_event, handler) => {
      appStateHandlers.push(handler as (state: string) => void);
      return {
        remove: () => {
          appStateHandlers = appStateHandlers.filter((item) => item !== handler);
        },
      } as ReturnType<typeof AppState.addEventListener>;
    });
  });

  afterEach(() => {
    jest.useRealTimers();
    jest.restoreAllMocks();
  });

  it("saves the draft when the backdrop is tapped", async () => {
    seed({});
    const rendered = await openReader();
    await openHighlight("h_first");
    await typeNote("Narrator of the book");
    await act(async () => {
      fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
    });
    await settle();
    expect(screen.queryByTestId("highlight-sheet")).toBeNull();
    expect(stored().notes).toEqual([expect.objectContaining({ id: "h_first", body: "Narrator of the book" })]);
    expect(mockSyncCalls).toContainEqual({ op: "putNote", id: "h_first", body: "Narrator of the book" });
    await rendered.unmount();
  });

  it("saves the draft on Android Back and consumes the press", async () => {
    seed({});
    const rendered = await openReader();
    await openHighlight("h_first");
    await typeNote("Back saves this");
    let handled = false;
    await act(async () => {
      handled = backHandlers[backHandlers.length - 1]();
    });
    await settle();
    expect(handled).toBe(true);
    expect(screen.queryByTestId("highlight-sheet")).toBeNull();
    expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Back saves this");
    await rendered.unmount();
  });

  it("does not delete an existing note when a cleared draft is dismissed", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    await typeNote("   ");
    await act(async () => {
      fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
    });
    await settle();
    expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Narrator");
    expect(mockSyncCalls.some((call) => call.op === "deleteNote")).toBe(false);
    await rendered.unmount();
  });

  it("saves the first highlight's draft when another highlight is opened", async () => {
    seed({});
    const rendered = await openReader();
    await openHighlight("h_first");
    await typeNote("First draft");
    await viewer({ type: "open-highlight", id: "h_second" });
    await settle();
    expect(screen.getByTestId("highlight-note-input").props.value).toBe("");
    expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("First draft");
    expect(stored().notes.some((note) => note.id === "h_second")).toBe(false);
    await rendered.unmount();
  });

  it("saves the draft when the app goes to the background", async () => {
    seed({});
    const rendered = await openReader();
    await openHighlight("h_first");
    await typeNote("Before backgrounding");
    await act(async () => {
      for (const handler of appStateHandlers) handler("background");
    });
    await settle();
    expect(screen.getByTestId("highlight-sheet")).toBeTruthy();
    expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Before backgrounding");
    await rendered.unmount();
  });

  it("removes a highlight with its note and Undo restores both, locally and through sync", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    await act(async () => {
      fireEvent.press(screen.getByTestId("remove-highlight"));
    });
    await settle();
    expect(screen.queryByTestId("highlight-sheet")).toBeNull();
    expect(stored().highlights.map((item) => item.id)).toEqual(["h_second"]);
    expect(stored().notes).toEqual([]);
    expect(mockSyncCalls).toEqual([{ op: "deleteHighlight", id: "h_first" }]);
    expect(injectedScripts.some((script) => script.includes('\\"type\\":\\"remove\\"'))).toBe(true);
    expect(screen.getByText("Highlight and note removed")).toBeTruthy();

    mockSyncCalls.length = 0;
    injectedScripts.length = 0;
    await act(async () => {
      fireEvent.press(screen.getByTestId("undo-remove-highlight"));
    });
    await settle();
    expect(screen.queryByTestId("undo-remove-toast")).toBeNull();
    expect(stored().highlights).toEqual([first, second]);
    expect(stored().notes).toEqual([savedNote]);
    expect(mockSyncCalls).toEqual([
      { op: "putHighlight", id: "h_first" },
      { op: "putNote", id: "h_first", body: "Narrator" },
    ]);
    expect(injectedScripts.some((script) => script.includes('\\"type\\":\\"paint\\"') && script.includes("h_first"))).toBe(
      true,
    );
    await rendered.unmount();
  });

  it("keeps an unsaved draft through remove and Undo", async () => {
    seed({});
    const rendered = await openReader();
    await openHighlight("h_first");
    await typeNote("Typed, never saved");
    await act(async () => {
      fireEvent.press(screen.getByTestId("remove-highlight"));
    });
    await settle();
    expect(stored().notes).toEqual([]);
    await act(async () => {
      fireEvent.press(screen.getByTestId("undo-remove-highlight"));
    });
    await settle();
    expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Typed, never saved");
    await rendered.unmount();
  });

  it("hides the Undo toast after its timeout and leaves the removal in place", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    jest.useFakeTimers();
    await act(async () => {
      fireEvent.press(screen.getByTestId("remove-highlight"));
    });
    expect(screen.getByTestId("undo-remove-toast")).toBeTruthy();
    await act(async () => {
      jest.advanceTimersByTime(UNDO_REMOVE_MS + 1);
    });
    expect(screen.queryByTestId("undo-remove-toast")).toBeNull();
    jest.useRealTimers();
    await settle();
    expect(stored().highlights.map((item) => item.id)).toEqual(["h_second"]);
    await rendered.unmount();
  });

  it("keeps the restored highlight and note when the removal's storage write lands after Undo", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    mockHoldWrites = true;
    await act(async () => {
      fireEvent.press(screen.getByTestId("remove-highlight"));
    });
    await settle();
    // Undo is enabled while the removal's write is still on its way to disk; this undo write is not held.
    mockHoldWrites = false;
    await act(async () => {
      fireEvent.press(screen.getByTestId("undo-remove-highlight"));
    });
    await settle();
    await releaseWrites();
    expect(stored().highlights).toEqual([first, second]);
    expect(stored().notes).toEqual([savedNote]);
    expect(mockSyncCalls).toEqual([
      { op: "deleteHighlight", id: "h_first" },
      { op: "putHighlight", id: "h_first" },
      { op: "putNote", id: "h_first", body: "Narrator" },
    ]);
    await rendered.unmount();
  });

  it("applies remove, Undo and an edit in order while every write is slow", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    mockHoldWrites = true;
    await act(async () => {
      fireEvent.press(screen.getByTestId("remove-highlight"));
    });
    await act(async () => {
      fireEvent.press(screen.getByTestId("undo-remove-highlight"));
    });
    await openHighlight("h_first");
    await typeNote("Edited after Undo");
    await act(async () => {
      fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
    });
    await releaseWrites();
    expect(stored().highlights).toEqual([first, second]);
    expect(stored().notes).toEqual([expect.objectContaining({ id: "h_first", body: "Edited after Undo" })]);
    expect(mockSyncCalls).toEqual([
      { op: "deleteHighlight", id: "h_first" },
      { op: "putHighlight", id: "h_first" },
      { op: "putNote", id: "h_first", body: "Narrator" },
      { op: "putNote", id: "h_first", body: "Edited after Undo" },
    ]);
    await rendered.unmount();
  });

  it("keeps both drafts when a dismissal's write is pending and another highlight is opened and switched", async () => {
    seed({});
    const rendered = await openReader();
    await openHighlight("h_first");
    mockHoldWrites = true;
    await typeNote("First, dismissed");
    await act(async () => {
      fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
    });
    await openHighlight("h_second");
    await typeNote("Second, switched away");
    await openHighlight("h_first");
    expect(screen.getByTestId("highlight-note-input").props.value).toBe("First, dismissed");
    await releaseWrites();
    expect(stored().notes.map((note) => [note.id, note.body])).toEqual([
      ["h_first", "First, dismissed"],
      ["h_second", "Second, switched away"],
    ]);
    expect(mockSyncCalls.filter((call) => call.op === "putNote")).toEqual([
      { op: "putNote", id: "h_first", body: "First, dismissed" },
      { op: "putNote", id: "h_second", body: "Second, switched away" },
    ]);
    await rendered.unmount();
  });

  it("keeps a draft saved on backgrounding while an earlier write is still pending", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    mockHoldWrites = true;
    await act(async () => {
      fireEvent.press(screen.getByTestId("remove-highlight"));
    });
    await openHighlight("h_second");
    await typeNote("Saved on background");
    await act(async () => {
      for (const handler of appStateHandlers) handler("background");
    });
    await releaseWrites();
    expect(stored().highlights.map((item) => item.id)).toEqual(["h_second"]);
    expect(stored().notes).toEqual([expect.objectContaining({ id: "h_second", body: "Saved on background" })]);
    expect(mockSyncCalls).toEqual([
      { op: "deleteHighlight", id: "h_first" },
      { op: "putNote", id: "h_second", body: "Saved on background" },
    ]);
    await rendered.unmount();
  });
});
