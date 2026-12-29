import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import * as Speech from "expo-speech";
import type { ReactElement } from "react";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { resetShelfWritesForTests } from "../reader/shelfWrites";
import type { Locator } from "../sync/wire";
import { AppSettingsProvider } from "./AppSettingsProvider";
import { BookReader } from "./BookReader";
import { sentMessages, shownHelp } from "./testing/viewer";

const mockInjectedScripts: string[] = [];
let mockLastWebUri: string | null = null;
let mockWebOnMessage: ((event: { nativeEvent: { data: string } }) => void) | null = null;
const mockStorage = new Map<string, string>();
const updatedPositions: Locator[] = [];
const stagedHighlights: string[] = [];

const parsedMessages = () => sentMessages(mockInjectedScripts);

jest.mock("../reader/bookText");
jest.mock("react-native-webview", () => {
  const React = jest.requireActual<typeof import("react")>("react");
  const { View } = jest.requireActual<typeof import("react-native")>("react-native");
  const MockWebView = React.forwardRef(function MockWebView(
    props: { testID?: string; source?: { uri?: string }; onMessage?: (event: { nativeEvent: { data: string } }) => void },
    ref: React.ForwardedRef<{ injectJavaScript: (script: string) => void }>,
  ) {
    mockLastWebUri = props.source?.uri ?? null;
    mockWebOnMessage = props.onMessage ?? null;
    React.useImperativeHandle(ref, () => ({
      injectJavaScript: (script: string) => {
        mockInjectedScripts.push(script);
      },
    }));
    return React.createElement(View, { testID: props.testID });
  });
  return { __esModule: true, default: MockWebView };
});

jest.mock("expo-speech", () => ({
  speak: jest.fn(),
  stop: jest.fn(async () => {}),
  getAvailableVoicesAsync: jest.fn(async () => [{ name: "Test voice" }]),
}));

jest.mock("expo-crypto", () => ({
  getRandomBytes: (count: number) => new Uint8Array(count).fill(9),
}));

jest.mock("expo-file-system", () => ({
  File: class MockFile {
    async text() {
      return "";
    }
  },
}));

jest.mock("../reader/installViewer", () => ({
  viewerRoot: async () => ({ uri: "file:///mock/viewer/" }),
}));

jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: jest.fn(async (key: string) => mockStorage.get(key) ?? null),
    setItem: jest.fn(async (key: string, value: string) => {
      mockStorage.set(key, value);
    }),
  },
}));

const mockSync = {
  status: {
    state: "synced" as const,
    pendingCount: 0,
    conflictCount: 0,
    pausedBookIds: [] as string[],
    lastSyncedAt: null,
  },
  isPaired: true,
  mergeShelf: <T,>(shelf: T) => shelf,
  applyLocalShelf: async (_bookId: string, _book: unknown, patch: { putHighlights?: { id: string }[] }) => {
    for (const h of patch.putHighlights ?? []) stagedHighlights.push(h.id);
  },
  openBook: jest.fn(async (): Promise<object | null> => null),
  updatePosition: (_bookId: string, locator: Locator) => {
    updatedPositions.push(locator);
  },
};

jest.mock("./sync/SyncProvider", () => ({
  useSync: () => mockSync,
}));

const markdownBook: LibraryBook = {
  id: "sha256:" + "ab".repeat(32),
  title: "Architecture",
  format: "markdown",
  fingerprint: "sha256:" + "ab".repeat(32),
  sha256: "ab".repeat(32),
  size: 120,
  filename: "architecture.md",
  source: "synced",
  cached: true,
  waitingForSpace: false,
  highlightCount: 0,
  noteCount: 0,
  progress: null,
  lastReadAt: 0,
};

const SAMPLE_MD = [
  "---",
  "title: Café Architecture",
  "---",
  "# Overview",
  "Offline Mermaid and $E = mc^2$ work smoothly.",
  "",
  "```mermaid",
  "graph TD",
  "  A --> B",
  "```",
].join("\n");

const SAMPLE_MD_BASE64 = Buffer.from(SAMPLE_MD, "utf8").toString("base64");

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

async function sendViewer(payload: object) {
  await act(async () => {
    mockWebOnMessage?.({ nativeEvent: { data: JSON.stringify(payload) } });
  });
}

describe("BookReader Markdown support", () => {
  beforeEach(() => {
    mockInjectedScripts.length = 0;
    updatedPositions.length = 0;
    stagedHighlights.length = 0;
    mockLastWebUri = null;
    mockWebOnMessage = null;
    mockStorage.clear();
    resetShelfWritesForTests();
    mockSync.openBook.mockResolvedValue(null);
  });

  afterEach(() => {
    jest.clearAllMocks();
  });

  it("opens HTML through the static viewer and saves selections and progress on the phone", async () => {
    const source = "<h1>Light</h1><p>Harbor</p>";
    const book = { ...markdownBook, format: "html" as const, filename: "Harbor.htm", source: "local" as const };
    await render(wrap(
      <BookReader book={book} loadBase64={async () => Buffer.from(source).toString("base64")}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    await sendViewer({ type: "ready", format: "markdown" });
    expect(screen.getByLabelText("Opening book")).toBeTruthy();
    expect(parsedMessages().map((message) => message.type)).toEqual(["set-room", "set-appearance", "open-html"]);
    expect(parsedMessages()).toContainEqual({ type: "open-html", source, title: book.title });
    await sendViewer({
      type: "corpus", slices: [{ markdownSection: 0, anchorID: "reader-html-0", section: "Light", text: "Harbor" }],
    });
    expect(screen.queryByLabelText("Opening book")).toBeNull();
    const anchor = "mdloc(s=0,a=reader-html-0)";
    await sendViewer({ type: "location", format: "markdown", anchor, section: "Light", progression: 0.5 });
    await sendViewer({ type: "selection", id: "s1", quote: "Harbor", before: "", after: "", sentence: "Harbor", cfi: anchor, section: "Light", rects: [] });
    expect(shownHelp(mockInjectedScripts)?.offer).toBe(true);
    await sendViewer({ type: "help-action", id: "s1", act: "color", value: "3" });
    await waitFor(() => expect([...mockStorage.values()].some((value) => value.includes("Harbor"))).toBe(true));
    expect([...mockStorage.values()].some((value) => value.includes('"progression":0.5'))).toBe(true);
    expect(updatedPositions).toEqual([]);
    expect(stagedHighlights).toEqual([]);
  });

  it.each([
    ["this phone left off", null, { type: "goto", anchor: "mdloc(s=1,a=light)", progression: 0.6, restoreScroll: true }],
    ["another device left a section", "", { type: "goto", anchor: "mdloc(s=1,a=light)", progression: 0.85 }],
    ["another device left off", "Light falls evenly.", { type: "reveal", markdownSection: 1, start: 6, end: 25 }],
  ])("opens a Markdown book where %s", async (_where, line, message) => {
    mockStorage.set(`reader.progress.${markdownBook.fingerprint}`, JSON.stringify({ anchor: "mdloc(s=1,a=light)", progression: 0.6, updatedAt: 5 }));
    if (line !== null) mockSync.openBook.mockResolvedValue({ locator: { format: "markdown", anchor: "mdloc(s=1,a=light)", progression: 0.85 }, line });
    await render(wrap(
      <BookReader book={markdownBook} loadBase64={async () => SAMPLE_MD_BASE64} onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    await sendViewer({ type: "ready", format: "markdown" });
    await sendViewer({ type: "corpus", slices: [
      { markdownSection: 0, anchorID: "overview", section: "Overview", text: "Overview" },
      { markdownSection: 1, anchorID: "light", section: "Light", text: "Light Light falls evenly." },
    ] });
    await waitFor(() => expect(parsedMessages()).toContainEqual(message));
    expect(mockSync.openBook).toHaveBeenCalledWith(markdownBook.fingerprint, expect.objectContaining({ anchor: "mdloc(s=1,a=light)", readAt: 5 }));
  });

  it("leaves another device's place alone until the reader moves on", async () => {
    mockSync.openBook.mockResolvedValue({ locator: { format: "markdown", anchor: "mdloc(s=0,a=light)" }, line: "It fades at dusk." });
    await render(wrap(
      <BookReader book={markdownBook} loadBase64={async () => SAMPLE_MD_BASE64} onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    await sendViewer({ type: "ready", format: "markdown" });
    const text = "Light falls evenly here. It fades at dusk. Then the lamps are lit.";
    await sendViewer({ type: "corpus", slices: [{ markdownSection: 0, anchorID: "light", section: "Light", text }] });
    await waitFor(() => expect(parsedMessages()).toContainEqual(expect.objectContaining({ type: "reveal" })));
    const see = async (progression: number, offset: number) => {
      await sendViewer({ type: "location", format: "markdown", anchor: "mdloc(s=0,a=light)", section: "Light", progression });
      await sendViewer({ type: "place", markdownSection: 0, offset });
    };
    // The page that has the line starts with an earlier one.
    await see(0, 0);
    expect(updatedPositions).toEqual([]);
    await see(0.6, text.indexOf("Then"));
    expect(updatedPositions).toEqual([{ format: "markdown", anchor: "mdloc(s=0,a=light)", progression: 0.6 }]);
  });

  it("starts Listen and Follow at the visible Markdown section and switches to Pace", async () => {
    await render(wrap(
      <BookReader book={markdownBook} loadBase64={async () => SAMPLE_MD_BASE64}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    await sendViewer({ type: "ready", format: "markdown" });
    await sendViewer({ type: "corpus", slices: [
      { markdownSection: 0, anchorID: "intro", section: "Intro", text: "Skipped." },
      { markdownSection: 1, anchorID: "overview", section: "Overview", text: "\nOverview\nRead this." },
    ] });
    await sendViewer({ type: "location", format: "markdown", anchor: "mdloc(s=1,a=overview)", section: "Overview" });
    await fireEvent.press(screen.getByTestId("reader-tool-tts"));
    expect(parsedMessages().at(-1)).toEqual({ type: "tts-position" });
    await sendViewer({ type: "tts-position", markdownSection: 1, offset: 0 });
    const speak = jest.mocked(Speech.speak);
    expect(speak.mock.calls[0]?.[0]).toBe("Overview");
    await act(async () => speak.mock.calls[0]![1]!.onStart?.());
    expect(parsedMessages().at(-1)).toEqual({ type: "tts-follow", markdownSection: 1, start: 1, end: 9 });
    await act(async () => speak.mock.calls[0]![1]!.onDone?.());
    expect(speak.mock.calls[1]?.[0]).toBe("Read this.");
    await act(async () => speak.mock.calls[1]![1]!.onStart?.());
    expect(parsedMessages().at(-1)).toEqual({ type: "tts-follow", markdownSection: 1, start: 10, end: 20 });
    await fireEvent.press(screen.getByTestId("tts-close"));
    expect(parsedMessages().at(-1)).toEqual({ type: "tts-stop" });
    await fireEvent.press(screen.getByTestId("reader-show-controls"));
    await fireEvent.press(screen.getByTestId("reader-tool-tts"));
    await sendViewer({ type: "tts-position", markdownSection: 1, offset: 14 });
    expect(speak.mock.calls[2]?.[0]).toBe("Read this.");
    await fireEvent.press(screen.getByTestId("tts-close"));
    await fireEvent.press(screen.getByTestId("reader-show-controls"));
    await fireEvent.press(screen.getByTestId("reader-tool-appearance"));
    await fireEvent.press(screen.getByTestId("reader-pacer-toggle"));
    expect(parsedMessages().at(-1)).toMatchObject({ type: "pacer-start" });
    await fireEvent.press(screen.getByTestId("pacer-close"));
    expect(parsedMessages().at(-1)).toEqual({ type: "pacer-stop" });
  });

  it("loads markdown.html, renders UTF-8 Markdown on ready, and handles selection + location sync", async () => {
    await render(
      wrap(
        <BookReader
          book={markdownBook}
          loadBase64={async () => SAMPLE_MD_BASE64}
          onBack={() => undefined}
          onOpenNotebook={() => undefined}
        />,
      ),
    );

    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    expect(mockLastWebUri).toBe("file:///mock/viewer/markdown.html");

    await sendViewer({ type: "ready", format: "markdown" });
    expect(parsedMessages().map((message) => message.type)).toEqual(["set-room", "set-appearance", "open-markdown"]);
    const open = parsedMessages()[2];
    expect(open?.type).toBe("open-markdown");
    if (open?.type === "open-markdown") {
      expect(open.title).toBe("Café Architecture");
      expect(open.html).toContain('class="md-frontmatter"');
      expect(open.html).toContain('class="md-mermaid"');
      expect(open.html).toContain("<math ");
      expect(open.html).toContain('data-anchor="overview"');
    }

    await sendViewer({
      type: "corpus",
      slices: [{ markdownSection: 0, anchorID: "overview", section: "Overview", text: "Overview Offline Mermaid" }],
    });
    await sendViewer({
      type: "location",
      format: "markdown",
      anchor: "mdloc(s=0,a=overview)",
      section: "Overview",
      progression: 0.5,
    });

    await waitFor(() => expect(screen.getByTestId("reader-position").props.children).toBe("Overview"));
    expect(updatedPositions).toContainEqual({
      format: "markdown",
      anchor: "mdloc(s=0,a=overview)",
      progression: 0.5,
    });

    await sendViewer({
      type: "selection",
      id: "s1",
      quote: "Mermaid",
      before: "Overview Offline ",
      after: " and",
      sentence: "Offline Mermaid and",
      cfi: "mdloc(s=0,a=overview,o=17,e=24)",
      section: "Overview",
      rects: [],
    });

    // Selecting saves nothing. A color does.
    expect(stagedHighlights).toEqual([]);
    await sendViewer({ type: "help-action", id: "s1", act: "color", value: "2" });
    await waitFor(() => expect(stagedHighlights).toHaveLength(1));
    expect(parsedMessages().some((msg) => msg.type === "paint")).toBe(true);
  });
});
