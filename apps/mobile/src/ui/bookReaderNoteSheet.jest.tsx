import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { AppState, BackHandler } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { HighlightRecord, NoteRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { parseShelf, serializeShelf, shelfKey, type BookShelf } from "../reader/shelf";
import { PUBLISH_TIMEOUT_MS, resetShelfWritesForTests } from "../reader/shelfWrites";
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
// When true, each sync outbox call waits until the test releases it (simulates a stuck publish).
let mockHoldPublish = false;
const mockHeldPublishes: (() => void)[] = [];
async function mockPublishGate() {
  if (mockHoldPublish) await new Promise<void>((resolve) => mockHeldPublishes.push(resolve));
}
// Stand-in for the sync engine's note records: pulled copies are clean, local puts make them dirty.
const mockEngineNotes = new Map<string, { note: NoteRecord; dirty: boolean }>();
let mockExtraRemoteHighlights: HighlightRecord[] = [];
function mockMergeShelf(shelf: BookShelf): BookShelf {
  const notes = new Map(shelf.notes.map((note) => [note.id, note]));
  for (const [id, record] of mockEngineNotes) {
    if (!notes.has(id) || !record.dirty) notes.set(id, record.note);
  }
  const highlights = [...shelf.highlights];
  for (const remote of mockExtraRemoteHighlights) {
    if (!highlights.some((item) => item.id === remote.id)) highlights.push(remote);
  }
  return { ...shelf, highlights, notes: [...notes.values()] };
}
const mockSync = {
  status: {
    state: "synced",
    pendingCount: 0,
    conflictCount: 0,
    pausedBookIds: [],
    lastSyncedAt: null,
  },
  isPaired: true,
  mergeShelf: (shelf: BookShelf) => mockMergeShelf(shelf),
  ensureBook: async (): Promise<void> => undefined,
  openBook: async () => null,
  updatePosition: () => undefined,
  putHighlight: async (_bookId: string, highlight: HighlightRecord) => {
    await mockPublishGate();
    mockSyncCalls.push({ op: "putHighlight", id: highlight.id });
  },
  putNote: async (_bookId: string, note: NoteRecord) => {
    await mockPublishGate();
    mockSyncCalls.push({ op: "putNote", id: note.id, body: note.body });
    mockEngineNotes.set(note.id, { note, dirty: true });
  },
  deleteHighlight: async (_bookId: string, id: string) => {
    await mockPublishGate();
    mockSyncCalls.push({ op: "deleteHighlight", id });
    mockEngineNotes.delete(id);
  },
  deleteNote: async (_bookId: string, id: string) => {
    await mockPublishGate();
    mockSyncCalls.push({ op: "deleteNote", id });
    mockEngineNotes.delete(id);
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

// null models an unpaired phone.
let mockSyncValue: typeof mockSync | null = mockSync;
jest.mock("../sync/SyncProvider", () => ({
  useSync: () => mockSyncValue,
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

/** Lets every held sync call through, in the order they were made, until none are left. */
async function releasePublishes() {
  mockHoldPublish = false;
  for (let round = 0; round < 50; round += 1) {
    await settle();
    const next = mockHeldPublishes.shift();
    if (!next) {
      await settle();
      if (mockHeldPublishes.length === 0) return;
      continue;
    }
    await act(async () => {
      next();
    });
  }
}

async function leaveToLibrary() {
  await act(async () => {
    fireEvent.press(screen.getByTestId("reader-library"));
  });
  await settle();
}

async function settle() {
  await act(async () => {
    await new Promise((resolve) => setImmediate(resolve));
  });
}

describe("BookReader note sheet keeps drafts and offers Undo", () => {
  afterEach(() => {
    resetShelfWritesForTests();
  });

  beforeEach(() => {
    injectedScripts.length = 0;
    mockSyncCalls.length = 0;
    mockStorage.clear();
    mockHoldWrites = false;
    mockHeldWrites.length = 0;
    mockHoldPublish = false;
    mockHeldPublishes.length = 0;
    mockEngineNotes.clear();
    mockExtraRemoteHighlights = [];
    mockSyncValue = mockSync;
    resetShelfWritesForTests();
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
    jest.useFakeTimers({ doNotFake: ["setImmediate"] });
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

  describe("across leaving and reopening the book", () => {
    it("keeps the newer draft when an older visit's save is still queued behind a stuck publish", async () => {
      seed({});
      mockHoldPublish = true;
      let rendered = await openReader();
      await openHighlight("h_first");
      await typeNote("First save");
      await act(async () => {
        fireEvent.press(screen.getByTestId("save-note"));
      });
      await settle();
      await openHighlight("h_first");
      await typeNote("Older draft");
      await leaveToLibrary();
      await rendered.unmount();

      rendered = await openReader();
      await openHighlight("h_first");
      expect(screen.getByTestId("highlight-note-input").props.value).toBe("Older draft");
      await typeNote("Newer draft");
      await act(async () => {
        fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
      });
      await settle();
      expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Newer draft");

      await releasePublishes();
      await releaseWrites();
      expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Newer draft");
      expect(mockSyncCalls.filter((call) => call.op === "putNote").map((call) => call.body)).toEqual([
        "First save",
        "Older draft",
        "Newer draft",
      ]);
      await rendered.unmount();
    });

    it("a timed-out draft cannot replace a later outbox note", async () => {
      seed({});
      const rendered = await openReader();
      jest.useFakeTimers({ doNotFake: ["setImmediate"] });
      const oldEnsureBook = jest.spyOn(mockSync, "ensureBook").mockImplementationOnce(mockPublishGate);
      try {
        mockHoldPublish = true;
        await openHighlight("h_first");
        await typeNote("Older");
        await act(async () => fireEvent.press(screen.getByTestId("save-note")));
        await settle();
        expect(mockHeldPublishes).toHaveLength(1);
        mockHoldPublish = false;
        await openHighlight("h_first");
        await typeNote("Newer");
        await act(async () => fireEvent.press(screen.getByTestId("save-note")));
        await act(async () => { jest.advanceTimersByTime(PUBLISH_TIMEOUT_MS + 1); });
        await settle();
        expect(mockEngineNotes.get("h_first")?.note.body).toBe("Newer");
        await releasePublishes();
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Newer");
        expect(mockEngineNotes.get("h_first")?.note.body).toBe("Newer");
      } finally {
        oldEnsureBook.mockRestore();
        await rendered.unmount();
        jest.useRealTimers();
      }
    });

    it("recovers a local draft whose publish never reached the outbox before process restart", async () => {
      seed({});
      const rendered = await openReader();
      mockEngineNotes.set("h_first", { note: { id: "h_first", body: "Remote" } as NoteRecord, dirty: false });
      const oldEnsureBook = jest.spyOn(mockSync, "ensureBook").mockImplementationOnce(mockPublishGate);
      try {
        mockHoldPublish = true;
        await openHighlight("h_first");
        await typeNote("Saved on phone");
        await act(async () => fireEvent.press(screen.getByTestId("save-note")));
        await settle();
        expect(mockHeldPublishes).toHaveLength(1);
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved on phone");
        await rendered.unmount();
        resetShelfWritesForTests();
        const reopened = await openReader();
        try {
          await openHighlight("h_first");
          expect(screen.getByTestId("highlight-note-input").props.value).toBe("Saved on phone");
        } finally {
          await reopened.unmount();
        }
      } finally {
        oldEnsureBook.mockRestore();
        await releasePublishes();
      }
    });

    it("shows a save whose storage write is still pending when the book is reopened", async () => {
      seed({});
      let rendered = await openReader();
      await openHighlight("h_first");
      mockHoldWrites = true;
      await typeNote("Not on disk yet");
      await leaveToLibrary();
      await rendered.unmount();
      expect(stored().notes).toEqual([]);

      rendered = await openReader();
      await openHighlight("h_first");
      expect(screen.getByTestId("highlight-note-input").props.value).toBe("Not on disk yet");
      await releaseWrites();
      expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Not on disk yet");
      await rendered.unmount();
    });

    it("keeps saving locally while a publish never finishes", async () => {
      seed({});
      mockHoldPublish = true;
      const rendered = await openReader();
      await openHighlight("h_first");
      await typeNote("One");
      await act(async () => {
        fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
      });
      await openHighlight("h_second");
      await typeNote("Two");
      await act(async () => {
        fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
      });
      await settle();
      expect(stored().notes.map((note) => [note.id, note.body])).toEqual([
        ["h_first", "One"],
        ["h_second", "Two"],
      ]);
      expect(mockSyncCalls).toEqual([]);
      await rendered.unmount();
    });

    it("does not let a stale pulled note replace a reopened book's queued edit", async () => {
      mockEngineNotes.set("h_first", { note: savedNote, dirty: false });
      seed({ notes: [savedNote] });
      mockHoldPublish = true;
      let rendered = await openReader();
      await openHighlight("h_first");
      await typeNote("Edited on the phone");
      await leaveToLibrary();
      await rendered.unmount();

      rendered = await openReader();
      await openHighlight("h_first");
      expect(screen.getByTestId("highlight-note-input").props.value).toBe("Edited on the phone");
      await act(async () => {
        fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
      });
      await releasePublishes();
      await settle();
      expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Edited on the phone");
      await openHighlight("h_first");
      expect(screen.getByTestId("highlight-note-input").props.value).toBe("Edited on the phone");
      await rendered.unmount();
    });

    it("does not write a sync merge over the stored shelf before the book has loaded", async () => {
      mockExtraRemoteHighlights = [highlight("h_remote", "sea", "the ")];
      seed({ notes: [savedNote] });
      const rendered = await openReader();
      await settle();
      await releaseWrites();
      expect(stored().highlights.map((item) => item.id)).toEqual(expect.arrayContaining(["h_first", "h_second"]));
      expect(stored().notes).toEqual([savedNote]);
      await rendered.unmount();
    });

    it("saves locally after unpairing while an earlier visit's publish is still stuck", async () => {
      seed({});
      mockHoldPublish = true;
      let rendered = await openReader();
      await openHighlight("h_first");
      await typeNote("Paired draft");
      await leaveToLibrary();
      await rendered.unmount();

      mockSyncValue = null;
      rendered = await openReader();
      await openHighlight("h_first");
      expect(screen.getByTestId("highlight-note-input").props.value).toBe("Paired draft");
      await typeNote("Unpaired draft");
      await act(async () => {
        fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
      });
      await releasePublishes();
      await settle();
      expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Unpaired draft");
      expect(mockSyncCalls.filter((call) => call.op === "putNote").map((call) => call.body)).toEqual(["Paired draft"]);
      await rendered.unmount();
    });

    it("saves the open draft when the reader unmounts without the header buttons", async () => {
      seed({});
      const rendered = await openReader();
      await openHighlight("h_first");
      await typeNote("Unmounted with sheet open");
      await rendered.unmount();
      await settle();
      expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Unmounted with sheet open");
    });

    it("keeps a newer edit across leaving and immediately reopening the book", async () => {
      seed({ notes: [savedNote] });
      const before = await openReader();
      let releasePublish: () => void = () => undefined;
      const firstPublish = new Promise<undefined>((resolve) => {
        releasePublish = () => resolve(undefined);
      });
      const ensureSpy = jest.spyOn(mockSync, "ensureBook").mockReturnValueOnce(firstPublish);
      try {
        await openHighlight("h_second");
        await typeNote("An unrelated edit");
        await act(async () => {
          fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
        });
        await openHighlight("h_first");
        await typeNote("Older draft");
        await leaveToLibrary();
        await before.unmount();

        const after = await openReader();
        await openHighlight("h_first");
        expect(screen.getByTestId("highlight-note-input").props.value).toBe("Older draft");
        await typeNote("Newer draft");
        await act(async () => {
          fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
        });
        await settle();
        await act(async () => {
          releasePublish();
        });
        await settle();
        expect({
          disk: stored().notes.find((note) => note.id === "h_first")?.body,
          sync: mockSyncCalls.at(-1)?.body,
        }).toEqual({
          disk: "Newer draft",
          sync: "Newer draft",
        });
        await after.unmount();
      } finally {
        ensureSpy.mockRestore();
      }
    });

    it("keeps the local save when a publish fails and sync still holds an older clean note", async () => {
      mockEngineNotes.set("h_first", { note: savedNote, dirty: false });
      seed({ notes: [savedNote] });
      const putSpy = jest.spyOn(mockSync, "putNote").mockRejectedValueOnce(new Error("offline"));
      try {
        let rendered = await openReader();
        await openHighlight("h_first");
        await typeNote("Saved locally offline");
        await act(async () => {
          fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
        });
        await settle();
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();

        rendered = await openReader();
        await openHighlight("h_first");
        expect(screen.getByTestId("highlight-note-input").props.value).toBe("Saved locally offline");
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();
      } finally {
        putSpy.mockRestore();
      }
    });

    it("merges an unrelated remote note after one failed publish", async () => {
      mockEngineNotes.set("h_first", { note: savedNote, dirty: false });
      seed({ notes: [savedNote] });
      const putSpy = jest.spyOn(mockSync, "putNote").mockRejectedValueOnce(new Error("offline"));
      try {
        let rendered = await openReader();
        await openHighlight("h_first");
        await typeNote("Saved locally offline");
        await act(async () => {
          fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
        });
        await settle();
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();
        mockEngineNotes.set("h_second", { note: { ...savedNote, id: "h_second", body: "New remote note" }, dirty: false });

        rendered = await openReader();
        await openHighlight("h_second");
        expect(screen.getByTestId("highlight-note-input").props.value).toBe("New remote note");
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();
      } finally {
        putSpy.mockRestore();
      }
    });

    it("merges an unrelated remote note even while an earlier publish keeps failing", async () => {
      mockEngineNotes.set("h_first", { note: savedNote, dirty: false });
      seed({ notes: [savedNote] });
      const putSpy = jest.spyOn(mockSync, "putNote").mockRejectedValue(new Error("offline"));
      try {
        let rendered = await openReader();
        await openHighlight("h_first");
        await typeNote("Saved locally offline");
        await act(async () => {
          fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
        });
        await settle();
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();

        mockEngineNotes.set("h_second", { note: { ...savedNote, id: "h_second", body: "Remote note while h_first failing" }, dirty: false });
        rendered = await openReader();
        await openHighlight("h_second");
        expect(screen.getByTestId("highlight-note-input").props.value).toBe("Remote note while h_first failing");
        await openHighlight("h_first");
        expect(screen.getByTestId("highlight-note-input").props.value).toBe("Saved locally offline");
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();
      } finally {
        putSpy.mockRestore();
      }
    });

    it("preserves a failed publish across process restart", async () => {
      mockEngineNotes.set("h_first", { note: savedNote, dirty: false });
      seed({ notes: [savedNote] });
      const putSpy = jest.spyOn(mockSync, "putNote").mockRejectedValueOnce(new Error("offline"));
      try {
        let rendered = await openReader();
        await openHighlight("h_first");
        await typeNote("Saved locally offline");
        await act(async () => {
          fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
        });
        await settle();
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();
        resetShelfWritesForTests();

        rendered = await openReader();
        await openHighlight("h_first");
        expect(screen.getByTestId("highlight-note-input").props.value).toBe("Saved locally offline");
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();
      } finally {
        putSpy.mockRestore();
      }
    });

    it("preserves a failed publish across restart even if retry also fails, while merging unrelated remote notes", async () => {
      mockEngineNotes.set("h_first", { note: savedNote, dirty: false });
      seed({ notes: [savedNote] });
      const putSpy = jest.spyOn(mockSync, "putNote").mockRejectedValue(new Error("offline"));
      try {
        let rendered = await openReader();
        await openHighlight("h_first");
        await typeNote("Still offline after restart");
        await act(async () => {
          fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
        });
        await settle();
        await rendered.unmount();
        resetShelfWritesForTests();
        mockEngineNotes.set("h_second", { note: { ...savedNote, id: "h_second", body: "Remote note after restart" }, dirty: false });

        rendered = await openReader();
        await openHighlight("h_first");
        expect(screen.getByTestId("highlight-note-input").props.value).toBe("Still offline after restart");
        await openHighlight("h_second");
        expect(screen.getByTestId("highlight-note-input").props.value).toBe("Remote note after restart");
        await rendered.unmount();
      } finally {
        putSpy.mockRestore();
      }
    });

    it("keeps the local save when a publish times out and sync still holds an older clean note", async () => {
      mockEngineNotes.set("h_first", { note: savedNote, dirty: false });
      seed({ notes: [savedNote] });
      const rendered = await openReader();
      jest.useFakeTimers();
      const ensureSpy = jest.spyOn(mockSync, "ensureBook").mockReturnValueOnce(new Promise<undefined>(() => undefined));
      try {
        await openHighlight("h_first");
        await typeNote("Saved before timeout");
        await act(async () => {
          fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
        });
        await act(async () => {
          jest.advanceTimersByTime(PUBLISH_TIMEOUT_MS + 1);
          for (let index = 0; index < 10; index += 1) await Promise.resolve();
        });
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved before timeout");

        await openHighlight("h_second");
        await typeNote("Second note after timeout");
        await act(async () => {
          fireEvent.press(screen.getByTestId("highlight-sheet-backdrop"));
        });
        await act(async () => {
          for (let index = 0; index < 10; index += 1) await Promise.resolve();
        });
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved before timeout");
        expect(stored().notes.find((note) => note.id === "h_second")?.body).toBe("Second note after timeout");
        expect(mockSyncCalls.filter((call) => call.op === "putNote").map((call) => [call.id, call.body])).toEqual([
          ["h_second", "Second note after timeout"],
        ]);
      } finally {
        ensureSpy.mockRestore();
        jest.useRealTimers();
        await rendered.unmount();
      }
    });
  });
});
