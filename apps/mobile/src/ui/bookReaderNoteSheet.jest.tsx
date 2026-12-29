import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { AccessibilityInfo, AppState, BackHandler } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { HighlightRecord, NoteRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import type { JumpTo } from "../shared/navigation";
import { parseProgress, progressKey, serializeProgress } from "../library/progress";
import { parseShelf, serializeShelf, shelfKey, type BookShelf } from "../shared/shelf";
import { resetShelfWritesForTests } from "../reader/shelfWrites";
import type { LocalShelfPatch } from "../sync/engine";
import type { RegisterBookRequest } from "../sync/wire";
import { AppSettingsProvider } from "./AppSettingsProvider";
import { BookReader, UNDO_MS } from "./BookReader";
import { helpBlock, sentMessages, shownHelp } from "./testing/viewer";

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
// Stand-in for the sync engine's highlight & note records: pulled copies are clean, local puts make them dirty.
const mockEngineHighlights = new Map<string, { highlight: HighlightRecord; deleted: boolean; dirty: boolean }>();
const mockEngineNotes = new Map<string, { note: NoteRecord; deleted?: boolean; dirty: boolean }>();
let mockExtraRemoteHighlights: HighlightRecord[] = [];
function mockMergeShelf(shelf: BookShelf): BookShelf {
  const highlights = new Map(shelf.highlights.map((h) => [h.id, h]));
  for (const [id, record] of mockEngineHighlights) {
    if (record.deleted) {
      highlights.delete(id);
    } else if (!highlights.has(id) || !record.dirty) {
      highlights.set(id, record.highlight);
    }
  }
  for (const remote of mockExtraRemoteHighlights) {
    if (!highlights.has(remote.id)) highlights.set(remote.id, remote);
  }
  const notes = new Map(shelf.notes.map((note) => [note.id, note]));
  for (const [id, record] of mockEngineNotes) {
    if (record.deleted) {
      notes.delete(id);
    } else if (!notes.has(id) || !record.dirty) {
      notes.set(id, record.note);
    }
  }
  return { ...shelf, highlights: [...highlights.values()], notes: [...notes.values()] };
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
  applyLocalShelf: (_bookId: string, _book: RegisterBookRequest, patch: LocalShelfPatch): Promise<void> => {
    // Mirrors SyncEngine.applyLocalShelf: stage synchronously in user order, then await persist.
    for (const id of patch.deleteHighlights ?? []) {
      mockSyncCalls.push({ op: "deleteHighlight", id });
      const prevH = mockEngineHighlights.get(id);
      if (prevH) mockEngineHighlights.set(id, { ...prevH, deleted: true, dirty: true });
      const prevN = mockEngineNotes.get(id);
      if (prevN) mockEngineNotes.set(id, { ...prevN, deleted: true, dirty: true });
    }
    for (const id of patch.deleteNotes ?? []) {
      mockSyncCalls.push({ op: "deleteNote", id });
      const prevN = mockEngineNotes.get(id);
      if (prevN) mockEngineNotes.set(id, { ...prevN, deleted: true, dirty: true });
    }
    for (const h of patch.putHighlights ?? []) {
      mockSyncCalls.push({ op: "putHighlight", id: h.id });
      mockEngineHighlights.set(h.id, { highlight: h, deleted: false, dirty: true });
    }
    for (const n of patch.putNotes ?? []) {
      mockSyncCalls.push({ op: "putNote", id: n.id, body: n.body });
      mockEngineNotes.set(n.id, { note: n, deleted: false, dirty: true });
    }
    return mockPublishGate();
  },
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

jest.mock("../reader/bookText");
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
jest.mock("./sync/SyncProvider", () => ({
  useSync: () => mockSyncValue,
}));

const book: LibraryBook = {
  id: "library-pdf",
  title: "Moby-Dick (Sample)",
  format: "pdf",
  fingerprint: "sha256:sample",
  sha256: "aa".repeat(32),
  size: 1024,
  filename: "ishmael-pdf.pdf",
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
      <AppSettingsProvider>{node}</AppSettingsProvider>
    </SafeAreaProvider>
  );
}

async function viewer(message: object) {
  await act(async () => {
    webOnMessage?.({ nativeEvent: { data: JSON.stringify(message) } });
  });
}

async function openReader(jumpTo?: JumpTo) {
  const rendered = await render(
    wrap(
      <BookReader
        book={book}
        jumpTo={jumpTo}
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
  expect(shownHelp(injectedScripts)?.id).toContain(`${id}-`);
}

/** Presses something on the help card, as the page reports it. */
async function press(act: string) {
  await viewer({ type: "help-action", id: shownHelp(injectedScripts)?.id, act });
}

async function typeNote(words: string) {
  await press(helpBlock(shownHelp(injectedScripts), "yours") ? "edit" : "write");
  const view = shownHelp(injectedScripts);
  await viewer({ type: "help-draft", id: view?.id, question: helpBlock(view, "write")?.question, words });
}

/** The note the card shows. */
function noteShown(): string | undefined {
  return helpBlock(shownHelp(injectedScripts), "yours")?.body;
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

describe("BookReader keeps what the reader writes and offers Undo", () => {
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
    mockEngineHighlights.clear();
    mockEngineNotes.clear();
    mockExtraRemoteHighlights = [];
    mockSyncValue = mockSync;
    resetShelfWritesForTests();
    webOnMessage = null;
    backHandlers = [];
    appStateHandlers = [];
    jest.spyOn(AccessibilityInfo, "isScreenReaderEnabled").mockResolvedValue(true); // The controls stay.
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

  it("saves the draft when the card is closed", async () => {
    seed({});
    const rendered = await openReader();
    await openHighlight("h_first");
    await typeNote("Narrator of the book");
    await press("close");
    await settle();
    expect(screen.getByText("Kept your note")).toBeTruthy();
    expect(stored().notes).toEqual([expect.objectContaining({ id: "h_first", body: "Narrator of the book" })]);
    expect(mockSyncCalls).toContainEqual({ op: "putNote", id: "h_first", body: "Narrator of the book" });
    await rendered.unmount();
  });

  it("saves the draft on Android Back and consumes the press", async () => {
    seed({});
    const rendered = await openReader();
    await openHighlight("h_first");
    await typeNote("Back saves this");
    const back = async () => {
      let handled = false;
      await act(async () => {
        handled = backHandlers[backHandlers.length - 1]();
      });
      expect(handled).toBe(true);
    };
    // One step at a time: from writing to the card, then out of it.
    await back();
    expect(shownHelp(injectedScripts)?.offer).toBe(true);
    await back();
    await settle();
    expect(shownHelp(injectedScripts)).toBeNull();
    expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Back saves this");
    await rendered.unmount();
  });

  it("does not delete an existing note when a cleared draft is dismissed", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    await typeNote("   ");
    await press("close");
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
    expect(shownHelp(injectedScripts)).toMatchObject({ offer: true, size: "word" });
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
    expect(helpBlock(shownHelp(injectedScripts), "write")?.words).toBe("Before backgrounding");
    expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Before backgrounding");
    await rendered.unmount();
  });

  it("removes a highlight with its note and Undo restores both, locally and through sync", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    await press("unhighlight");
    await settle();
    expect(shownHelp(injectedScripts)).toBeNull();
    expect(stored().highlights.map((item) => item.id)).toEqual(["h_second"]);
    expect(stored().notes).toEqual([]);
    expect(mockSyncCalls).toEqual([{ op: "deleteHighlight", id: "h_first" }]);
    expect(injectedScripts.some((script) => script.includes('\\"type\\":\\"remove\\"'))).toBe(true);
    expect(screen.getByText("Highlight and note removed")).toBeTruthy();

    mockSyncCalls.length = 0;
    injectedScripts.length = 0;
    await act(async () => {
      fireEvent.press(screen.getByTestId("undo-action"));
    });
    await settle();
    expect(screen.queryByTestId("undo-toast")).toBeNull();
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
    await press("back");
    await press("unhighlight");
    await settle();
    expect(stored().notes).toEqual([]);
    await act(async () => {
      fireEvent.press(screen.getByTestId("undo-action"));
    });
    await settle();
    expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Typed, never saved");
    await rendered.unmount();
  });

  it("deletes a note alone, leaves its highlight, and brings it back with Undo", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    await press("delete");
    await settle();
    expect(screen.getByText("Note deleted")).toBeTruthy();
    expect(stored()).toMatchObject({ highlights: [first, second], notes: [] });
    expect(mockSyncCalls).toEqual([{ op: "deleteNote", id: "h_first" }]);
    await fireEvent.press(screen.getByTestId("undo-action"));
    await settle();
    expect(stored().notes).toEqual([savedNote]);
    expect(mockEngineNotes.get("h_first")).toMatchObject({ deleted: false, dirty: true });
    await rendered.unmount();
  });

  it("points to a source line without showing the review answer", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader({ highlightId: savedNote.id, sourceOnly: true });
    expect(noteShown()).toBeUndefined();
    expect(sentMessages(injectedScripts)).toContainEqual({ type: "glow", id: savedNote.id });
    await rendered.unmount();
  });

  it("still opens a note when the same passage is followed from the notebook", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader({ highlightId: savedNote.id });
    expect(noteShown()).toBe(savedNote.body);
    await rendered.unmount();
  });

  it("keeps a note on a line that is not highlighted, marks the line, and opens it from there", async () => {
    seed({ highlights: [] });
    const rendered = await openReader();
    await viewer({ type: "selection", id: "s1", quote: "the white whale", before: "Call me Ishmael. ", after: "", sentence: "the white whale", page: 1, rects: [] });
    await typeNote("Not a fish");
    await press("keep");
    await settle();
    const [note] = stored().notes;
    expect(note).toMatchObject({ quote: "the white whale", prefix: "Call me Ishmael. ", body: "Not a fish", page: 1, ai: false, scope: "passage" });
    expect(stored().highlights).toEqual([]);
    expect(mockSyncCalls).toEqual([{ op: "putNote", id: note!.id, body: "Not a fish" }]);
    const sent = sentMessages(injectedScripts);
    expect(sent).toContainEqual({ type: "paint", highlight: expect.objectContaining({ id: note!.id, look: "note" }) });
    expect(sent.at(-1)).toEqual({ type: "glow", id: note!.id });
    await openHighlight(note!.id);
    expect(noteShown()).toBe("Not a fish");
    await press("delete");
    await settle();
    expect(stored().notes).toEqual([]);
    expect(mockSyncCalls.at(-1)).toEqual({ op: "deleteNote", id: note!.id });
    expect(sentMessages(injectedScripts)).toContainEqual({ type: "remove", id: note!.id });
    await rendered.unmount();
  });

  it("hides the Undo toast after its timeout and leaves the removal in place", async () => {
    seed({ notes: [savedNote] });
    const rendered = await openReader();
    await openHighlight("h_first");
    jest.useFakeTimers({ doNotFake: ["setImmediate"] });
    await press("unhighlight");
    expect(screen.getByTestId("undo-toast")).toBeTruthy();
    await act(async () => {
      jest.advanceTimersByTime(UNDO_MS + 1);
    });
    expect(screen.queryByTestId("undo-toast")).toBeNull();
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
    await press("unhighlight");
    await settle();
    // Undo is enabled while the removal's write is still on its way to disk; this undo write is not held.
    mockHoldWrites = false;
    await act(async () => {
      fireEvent.press(screen.getByTestId("undo-action"));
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
    await press("unhighlight");
    await act(async () => {
      fireEvent.press(screen.getByTestId("undo-action"));
    });
    await openHighlight("h_first");
    await typeNote("Edited after Undo");
    await press("close");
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
    await press("close");
    await openHighlight("h_second");
    await typeNote("Second, switched away");
    await openHighlight("h_first");
    expect(noteShown()).toBe("First, dismissed");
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
    await press("unhighlight");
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
    it("save A, unmount, remount, save B before A's shelf write lands: storage, outbox and sheet show B", async () => {
      seed({});
      mockHoldWrites = true;
      let rendered = await openReader();
      await openHighlight("h_first");
      await typeNote("Draft A");
      await leaveToLibrary();
      await rendered.unmount();

      // A's AsyncStorage write has not landed yet, but remount sees A via the overlay.
      expect(stored().notes).toEqual([]);
      rendered = await openReader();
      await openHighlight("h_first");
      expect(noteShown()).toBe("Draft A");

      // Save B while A's shelf write is still held.
      await typeNote("Draft B");
      await press("close");
      await settle();

      // Release held disk writes: A writes first, then B writes last.
      await releaseWrites();
      await settle();

      expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Draft B");
      expect(mockEngineNotes.get("h_first")?.note.body).toBe("Draft B");
      expect(mockSyncCalls.filter((call) => call.op === "putNote").map((call) => call.body)).toEqual([
        "Draft A",
        "Draft B",
      ]);
      await openHighlight("h_first");
      expect(noteShown()).toBe("Draft B");
      await rendered.unmount();
    });

    it("delayed Remove then Undo ends live in storage, sheet, and outbox", async () => {
      seed({ notes: [savedNote] });
      mockHoldPublish = true;
      const rendered = await openReader();
      await openHighlight("h_first");
      await press("unhighlight");
      await waitFor(() => expect(screen.getByTestId("undo-action")).toBeTruthy());
      await act(async () => {
        fireEvent.press(screen.getByTestId("undo-action"));
      });
      await releasePublishes();
      await settle();

      expect(stored().highlights.map((h) => h.id)).toEqual(["h_first", "h_second"]);
      expect(stored().notes.find((n) => n.id === "h_first")?.body).toBe("Narrator");
      expect(mockEngineHighlights.get("h_first")?.deleted).toBe(false);
      expect(mockEngineNotes.get("h_first")?.deleted).toBe(false);
      await openHighlight("h_first");
      expect(noteShown()).toBe("Narrator");
      await rendered.unmount();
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
      expect(noteShown()).toBe("Not on disk yet");
      await releaseWrites();
      expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Not on disk yet");
      await rendered.unmount();
    });

    it("stages synchronously in user order and protects dirty edits from stale remote merge on reopen", async () => {
      mockEngineNotes.set("h_first", { note: savedNote, dirty: false });
      seed({ notes: [savedNote] });
      mockHoldPublish = true;
      let rendered = await openReader();
      await openHighlight("h_first");
      await typeNote("Edited on the phone");
      await leaveToLibrary();
      await rendered.unmount();

      // Even while engine persist is still held, the dirty record is already staged synchronously.
      expect(mockEngineNotes.get("h_first")?.dirty).toBe(true);
      expect(mockEngineNotes.get("h_first")?.note.body).toBe("Edited on the phone");

      rendered = await openReader();
      await openHighlight("h_first");
      expect(noteShown()).toBe("Edited on the phone");
      await press("close");
      await releasePublishes();
      await settle();
      expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Edited on the phone");
      await openHighlight("h_first");
      expect(noteShown()).toBe("Edited on the phone");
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

    it("saves locally after unpairing while an earlier visit's engine persist is still pending", async () => {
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
      expect(noteShown()).toBe("Paired draft");
      await typeNote("Unpaired draft");
      await press("close");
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

    it("keeps saving locally and merges unrelated remote records when engine persist fails", async () => {
      mockEngineNotes.set("h_first", { note: savedNote, dirty: false });
      seed({ notes: [savedNote] });
      const applySpy = jest.spyOn(mockSync, "applyLocalShelf").mockImplementationOnce((_bookId, _book, patch) => {
        for (const n of patch.putNotes ?? []) {
          mockSyncCalls.push({ op: "putNote", id: n.id, body: n.body });
          mockEngineNotes.set(n.id, { note: n, dirty: true });
        }
        return Promise.reject(new Error("disk full"));
      });
      try {
        let rendered = await openReader();
        await openHighlight("h_first");
        await typeNote("Saved locally offline");
        await press("close");
        await settle();
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();

        mockEngineNotes.set("h_second", {
          note: { ...savedNote, id: "h_second", body: "Remote note on h_second" },
          dirty: false,
        });
        rendered = await openReader();
        await openHighlight("h_second");
        expect(noteShown()).toBe("Remote note on h_second");
        await openHighlight("h_first");
        expect(noteShown()).toBe("Saved locally offline");
        expect(stored().notes.find((note) => note.id === "h_first")?.body).toBe("Saved locally offline");
        await rendered.unmount();
      } finally {
        applySpy.mockRestore();
      }
    });

    it("restores saved local page on reopen and ignores transient page-1 location messages", async () => {
      seed({});
      mockStorage.set(
        progressKey(book.fingerprint),
        serializeProgress({ page: 6, pageCount: 10, updatedAt: 1234 }),
      );
      const rendered = await openReader();
      // Transient page-1 location before the viewer reaches page 6 must not clobber saved progress.
      await act(async () => {
        webOnMessage?.({
          nativeEvent: {
            data: JSON.stringify({ type: "location", format: "pdf", page: 1, pageCount: 10 }),
          },
        });
      });
      await settle();

      const sentGoto = injectedScripts.some((script) => script.includes('\\"type\\":\\"goto\\"') && script.includes('\\"page\\":6'));
      expect(sentGoto).toBe(true);
      const savedAfterOpen = parseProgress(mockStorage.get(progressKey(book.fingerprint)) ?? null);
      expect(savedAfterOpen?.page).toBe(6);

      // Once the viewer arrives at page 6, subsequent navigation persists normally.
      await act(async () => {
        webOnMessage?.({
          nativeEvent: {
            data: JSON.stringify({ type: "location", format: "pdf", page: 6, pageCount: 10 }),
          },
        });
        webOnMessage?.({
          nativeEvent: {
            data: JSON.stringify({ type: "location", format: "pdf", page: 7, pageCount: 10 }),
          },
        });
      });
      await settle();
      expect(parseProgress(mockStorage.get(progressKey(book.fingerprint)) ?? null)?.page).toBe(7);
      await rendered.unmount();
    });
  });
});
