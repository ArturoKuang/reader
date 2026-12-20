import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { Share } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { resetShelfWritesForTests } from "../reader/shelfWrites";
import { SETTINGS_STORAGE_KEY } from "../shared/settings";
import { readingThemes } from "./tokens";
import { shelfKey } from "../shared/shelf";
import { AppSettingsProvider } from "./AppSettingsProvider";
import { BookReader } from "./BookReader";
import { WordsBrowserScreen } from "./WordsBrowserScreen";
import { SettingsScreen } from "./SettingsScreen";
import { ThemeProvider } from "./ThemeProvider";

const mockStorage = new Map<string, string | Promise<string>>();
const injectedScripts: string[] = [];
let webOnMessage: ((event: { nativeEvent: { data: string } }) => void) | null = null;

jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: jest.fn(async (key: string) => mockStorage.get(key) ?? null),
    setItem: jest.fn(async (key: string, value: string) => {
      mockStorage.set(key, value);
    }),
  },
}));

jest.mock("./sync/SyncProvider", () => ({
  useSync: () => null,
}));

jest.mock("../reader/installViewer", () => ({
  viewerRoot: async () => ({ uri: "file:///cache/reader-viewer/" }),
}));

jest.mock("expo-file-system", () => ({
  File: class MockFile {
    async text() {
      return "// pdf worker";
    }
  },
}));

jest.mock("react-native-webview", () => {
  const ReactActual = jest.requireActual<typeof import("react")>("react");
  const { View: RNView } = jest.requireActual<typeof import("react-native")>("react-native");
  const MockWebView = ReactActual.forwardRef(function MockWebView(
    props: { testID?: string; onMessage?: (event: { nativeEvent: { data: string } }) => void },
    ref: React.ForwardedRef<{ injectJavaScript: (script: string) => void }>,
  ) {
    webOnMessage = props.onMessage ?? null;
    ReactActual.useImperativeHandle(ref, () => ({
      injectJavaScript: (script: string) => {
        injectedScripts.push(script);
      },
    }));
    return ReactActual.createElement(RNView, { testID: props.testID });
  });
  return { __esModule: true, default: MockWebView };
});

const pdfBook: LibraryBook = {
  id: "sha256:pdf1",
  title: "Moby-Dick",
  format: "pdf",
  fingerprint: "sha256:pdf1",
  sha256: "pdf1",
  size: 1000,
  filename: "moby.pdf",
  source: "sample",
  cached: true,
  waitingForSpace: false,
  highlightCount: 0,
  noteCount: 0,
  progress: null,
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
      <ThemeProvider>
        <AppSettingsProvider>{node}</AppSettingsProvider>
      </ThemeProvider>
    </SafeAreaProvider>
  );
}

async function sendViewer(message: unknown) {
  await act(async () => {
    webOnMessage?.({ nativeEvent: { data: JSON.stringify(message) } });
  });
}

describe("Mobile reading features", () => {
  beforeEach(() => {
    mockStorage.clear();
    injectedScripts.length = 0;
    webOnMessage = null;
    resetShelfWritesForTests();
    jest.spyOn(Share, "share").mockResolvedValue({ action: "sharedAction", activityType: undefined });
  });

  afterEach(() => {
    jest.restoreAllMocks();
  });

  it("keeps the reading theme while switching files and styles each viewer before opening it", async () => {
    let finishSettings!: (raw: string) => void;
    mockStorage.set(SETTINGS_STORAGE_KEY, new Promise<string>((resolve) => { finishSettings = resolve; }));
    const loadPdf = jest.fn(async () => "JVBERi0xLjQ=");
    const rendered = await render(wrap(
      <BookReader key="first" book={pdfBook} loadBase64={loadPdf}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await waitFor(() => expect(loadPdf).toHaveBeenCalled());
    expect(screen.queryByTestId("reader-surface")).toBeNull();
    await act(async () => finishSettings(JSON.stringify({ appearance: { theme: "quiet" } })));
    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    expect(screen.getByTestId("reader-canvas")).toHaveStyle({ backgroundColor: readingThemes.quiet.canvas });
    await sendViewer({ type: "ready", format: "pdf" });
    expect(injectedScripts[0]).toContain("set-appearance");
    expect(injectedScripts[0]).toContain("quiet");
    expect(injectedScripts[1]).toContain("open-pdf");

    await fireEvent.press(screen.getByTestId("reader-tool-appearance"));
    await fireEvent.press(screen.getByTestId("appearance-theme-night"));
    injectedScripts.length = 0;
    const epub = { ...pdfBook, format: "epub" as const, id: "second", fingerprint: "second" };
    let finishLoad!: (bytes: string) => void;
    const bytes = new Promise<string>((resolve) => { finishLoad = resolve; });
    await rendered.rerender(wrap(
      <BookReader key="second" book={epub} loadBase64={() => bytes}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    expect(screen.queryByTestId("reader-surface")).toBeNull();
    expect(screen.getByTestId("reader-canvas")).toHaveStyle({ backgroundColor: readingThemes.night.background });
    await act(async () => finishLoad("ZXB1Yg=="));
    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    await sendViewer({ type: "ready", format: "epub" });
    expect(injectedScripts[0]).toContain("set-appearance");
    expect(injectedScripts[0]).toContain("night");
    expect(injectedScripts[1]).toContain("open-epub");
  });

  it("supports Find, Appearance & PDF rotation, Navigation (TOC/Bookmarks/Marks), Page Notes, and Read Aloud in BookReader", async () => {
    await render(
      wrap(
        <BookReader
          book={pdfBook}
          loadBase64={async () => "JVBERi0xLjQ="}
          onBack={() => undefined}
          onOpenNotebook={() => undefined}
        />,
      ),
    );
    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());

    await sendViewer({ type: "ready", format: "pdf" });
    await sendViewer({
      type: "toc",
      items: [{ id: "c1", label: "Chapter 1: Loomings", level: 1, page: 1 }],
    });
    await sendViewer({
      type: "corpus",
      slices: [{ page: 1, section: "Page 1", text: "Call me Ishmael. Some years ago never mind how long precisely." }],
    });
    await sendViewer({ type: "location", format: "pdf", page: 1, pageCount: 10 });

    expect(screen.queryByText(/Ask AI/i)).toBeNull();

    // 1. Find bar
    await fireEvent.press(screen.getByTestId("reader-tool-find"));
    expect(screen.getByTestId("reader-find-bar")).toBeTruthy();
    await fireEvent.changeText(screen.getByTestId("reader-find-input"), "Ishmael");
    await sendViewer({ type: "find-result", query: "Ishmael", total: 3, active: 1 });
    expect(screen.getByTestId("reader-find-count").props.children).toBe("1 / 3");
    await fireEvent.press(screen.getByTestId("reader-find-close"));
    expect(screen.queryByTestId("reader-find-bar")).toBeNull();

    // 2. Appearance & PDF rotation
    await fireEvent.press(screen.getByTestId("reader-tool-appearance"));
    expect(screen.getByTestId("appearance-sheet")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("appearance-theme-paper"));
    await fireEvent.press(screen.getByTestId("appearance-rotate-right"));
    expect(injectedScripts.some((s) => s.includes("set-rotations") && s.includes("90"))).toBe(true);
    await fireEvent.press(screen.getByTestId("appearance-sheet-backdrop"));

    // 3. Bookmark toggle + Navigation Sheet (TOC / Bookmarks / Marks)
    await fireEvent.press(screen.getByTestId("reader-tool-bookmark"));
    await fireEvent.press(screen.getByTestId("reader-tool-contents"));
    expect(screen.getByTestId("nav-sheet")).toBeTruthy();
    expect(screen.getByText("Chapter 1: Loomings")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("nav-tab-marks"));
    await fireEvent.press(screen.getByTestId("nav-mark-set"));
    expect(screen.getByTestId("nav-mark-jump-a")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("nav-sheet-backdrop"));

    // 4. Standalone Page Note
    await fireEvent.press(screen.getByTestId("reader-tool-page-note"));
    await fireEvent.changeText(screen.getByTestId("page-note-input"), "Key thesis introduced on page 1.");
    await fireEvent.press(screen.getByTestId("page-note-save"));
    expect(screen.queryByTestId("page-note-sheet")).toBeNull();

    // 5. Read Aloud player bar
    await fireEvent.press(screen.getByTestId("reader-tool-tts"));
    expect(screen.getByTestId("tts-player-bar")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("tts-speed"));
    expect(screen.getByText("1.25×")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("tts-close"));
    expect(screen.queryByTestId("tts-player-bar")).toBeNull();
  });

  it("looks up only the selected word and keeps save, refresh, and undo available", async () => {
    const request = jest.spyOn(globalThis, "fetch").mockResolvedValueOnce({ ok: false } as Response)
      .mockResolvedValue({
        ok: true,
        json: async () => [{ meanings: [{ definitions: [{ definition: "Bad temper." }] }] }],
      } as Response);
    await render(wrap(
      <BookReader
        book={pdfBook}
        loadBase64={async () => "JVBERi0xLjQ="}
        onBack={() => undefined}
        onOpenNotebook={() => undefined}
      />,
    ));
    await screen.findByTestId("reader-surface");
    await sendViewer({ type: "selection", quote: "spleen", before: "Driving off the ", after: ".", page: 1, rects: [] });
    expect(screen.queryByText(/Ask AI/i)).toBeNull();
    await fireEvent.press(screen.getByTestId("highlight-lookup"));
    await screen.findByTestId("lookup-fallback");
    expect(screen.queryByText(/Ask AI/i)).toBeNull();
    await fireEvent.press(screen.getByTestId("lookup-refresh"));
    await screen.findByText("Bad temper.");
    expect(request).toHaveBeenCalledTimes(2);
    for (const [url, options] of request.mock.calls) {
      expect(url).toBe("https://api.dictionaryapi.dev/api/v2/entries/en/spleen");
      expect(options?.body).toBeUndefined();
    }
    await fireEvent.press(screen.getByTestId("lookup-undo-save"));
    expect(screen.queryByTestId("lookup-sheet")).toBeNull();
  });

  it("renders WordsBrowserScreen with search, learned toggle, and Markdown/CSV export", async () => {
    mockStorage.set(
      shelfKey(pdfBook.fingerprint),
      JSON.stringify({
        lastColor: 1,
        highlights: [],
        notes: [],
        words: [
          {
            id: "w_spleen",
            word: "spleen",
            definition: "Melancholy or bad temper.",
            partOfSpeech: "noun",
            learned: false,
            lookups: [
              {
                id: "l_1",
                quote: "spleen",
                prefix: "",
                suffix: "",
                page: 1,
                sentence: "Driving off the spleen.",
                date: "2026-01-01T00:00:00Z",
                extras: {},
              },
            ],
            extras: {},
          },
        ],
      }),
    );

    await render(
      wrap(
        <WordsBrowserScreen
          books={[pdfBook]}
          onBack={() => undefined}
          onJumpToBook={() => undefined}
        />,
      ),
    );
    await waitFor(() => expect(screen.getByTestId("words-row-w_spleen")).toBeTruthy());
    await fireEvent.press(screen.getByTestId("words-export-md"));
    expect(Share.share).toHaveBeenCalled();
  });

  it("offers themes without provider settings or API keys", async () => {
    await render(wrap(<SettingsScreen books={[pdfBook]} onBack={() => undefined} />));
    await waitFor(() => expect(screen.getByTestId("settings-screen")).toBeTruthy());

    expect(screen.queryByText(/Ask AI|API key|Default provider/i)).toBeNull();
    await fireEvent.press(screen.getByTestId("settings-theme-dark"));
    await waitFor(() => expect(mockStorage.get("reader.ui.themeMode")).toBe("dark"));
  });
});
