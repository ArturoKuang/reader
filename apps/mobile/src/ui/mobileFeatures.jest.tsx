import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { AccessibilityInfo, Animated, Share } from "react-native";
import * as Speech from "expo-speech";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { resetShelfWritesForTests } from "../reader/shelfWrites";
import * as studio from "../reader/studioTutor";
import { SETTINGS_STORAGE_KEY } from "../shared/settings";
import { paletteFor, readingThemes } from "./tokens";
import { parseShelf, shelfKey } from "../shared/shelf";
import { AppSettingsProvider } from "./AppSettingsProvider";
import { BookReader } from "./BookReader";
import { placeCard } from "./reader/PassageCard";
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

jest.mock("expo-speech", () => ({
  getAvailableVoicesAsync: jest.fn(async () => [{ name: "Test voice" }]),
  speak: jest.fn(),
  stop: jest.fn(async () => {}),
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
    jest.mocked(Speech.speak).mockClear();
    jest.mocked(Speech.stop).mockClear();
    // Assert synchronous controls with Reduce Motion on. cardMotion.jest.tsx
    // exercises the timings and interrupted transitions with motion enabled.
    jest.spyOn(AccessibilityInfo, "isReduceMotionEnabled").mockResolvedValue(true);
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
    expect(screen.getByTestId("reader-title")).toHaveStyle({ color: paletteFor("dark").ink, fontStyle: "italic" });
    expect(screen.getByTestId("reader-position")).toHaveStyle({ color: paletteFor("dark").inkSecondary });
    await sendViewer({ type: "ready", format: "pdf" });
    expect(injectedScripts[0]).toContain("set-appearance");
    expect(injectedScripts[0]).toContain("quiet");
    expect(injectedScripts[1]).toContain("open-pdf");

    await fireEvent.press(screen.getByTestId("reader-tools"));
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

    expect(screen.queryByTestId("tutor-card")).toBeNull();

    // 1. Find bar
    await fireEvent.press(screen.getByTestId("reader-tools"));
    await fireEvent.press(screen.getByTestId("reader-tool-find"));
    expect(screen.getByTestId("reader-find-bar")).toBeTruthy();
    await fireEvent.changeText(screen.getByTestId("reader-find-input"), "Ishmael");
    await sendViewer({ type: "find-result", query: "Ishmael", total: 3, active: 1 });
    expect(screen.getByTestId("reader-find-count").props.children).toBe("1 / 3");
    await fireEvent.press(screen.getByTestId("reader-find-close"));
    expect(screen.queryByTestId("reader-find-bar")).toBeNull();

    // 2. Appearance & PDF rotation
    await fireEvent.press(screen.getByTestId("reader-tools"));
    await fireEvent.press(screen.getByTestId("reader-tool-appearance"));
    expect(screen.getByTestId("appearance-sheet")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("appearance-theme-paper"));
    await fireEvent.press(screen.getByTestId("appearance-rotate-right"));
    expect(injectedScripts.some((s) => s.includes("set-rotations") && s.includes("90"))).toBe(true);
    await fireEvent.press(screen.getByTestId("appearance-sheet-backdrop"));

    // 3. Bookmark toggle + Navigation Sheet (TOC / Bookmarks / Marks)
    await fireEvent.press(screen.getByTestId("reader-tools"));
    await fireEvent.press(screen.getByTestId("reader-tool-bookmark"));
    await fireEvent.press(screen.getByTestId("reader-tool-contents"));
    expect(screen.getByTestId("nav-sheet")).toBeTruthy();
    expect(screen.getByText("Chapter 1: Loomings")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("nav-tab-marks"));
    await fireEvent.press(screen.getByTestId("nav-mark-set"));
    expect(screen.getByTestId("nav-mark-jump-a")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("nav-sheet-backdrop"));

    // 4. Standalone Page Note
    await fireEvent.press(screen.getByTestId("reader-tools"));
    await fireEvent.press(screen.getByTestId("reader-tool-page-note"));
    await fireEvent.changeText(screen.getByTestId("page-note-input"), "Key thesis introduced on page 1.");
    await sendViewer({ type: "location", format: "pdf", page: 2, pageCount: 10 });
    await fireEvent.press(screen.getByTestId("page-note-save"));
    expect(screen.queryByTestId("page-note-sheet")).toBeNull();
    await waitFor(() => expect(parseShelf(mockStorage.get(shelfKey(pdfBook.fingerprint)) as string).notes[0])
      .toMatchObject({ page: 1, scope: "page", body: "Key thesis introduced on page 1." }));

    // 5. Read Aloud player bar
    await fireEvent.press(screen.getByTestId("reader-tool-tts"));
    expect(screen.getByTestId("tts-player-bar")).toBeTruthy();
    expect(screen.getByTestId("reader-position").props.children).toBe("p. 2 of 10");
    await fireEvent.press(screen.getByTestId("tts-speed"));
    expect(screen.getByText("1.25×")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("tts-close"));
    expect(screen.queryByTestId("tts-player-bar")).toBeNull();
  });

  it("anchors below the passage and stays within narrow, keyboard and tablet viewports", () => {
    const anchor = { top: 0.2, bottom: 0.25, x: 0.8 };
    const phone = placeCard(390, 600, anchor, 220);
    expect(phone).toMatchObject({ left: 28, top: 160, width: 334, side: "below" });
    const tablet = placeCard(1024, 600, { ...anchor, top: 0.8, bottom: 0.98 }, 220);
    expect(tablet).toMatchObject({ left: 476, top: 250, width: 520, side: "above" });
    const short = placeCard(320, 156, anchor, 220);
    expect(short.side).toBe("floating");
    expect(short.top + short.maxHeight).toBeLessThan(156);
    expect(placeCard(390, 600, null, 220).side).toBe("floating");
  });

  it("only asks on request and appends an editable answer to the attached note without replacing it", async () => {
    const origin = "https://studio.example.ts.net:8443";
    mockStorage.set(studio.STUDIO_KEY, origin);
    const request = jest.spyOn(studio, "studioRequest").mockResolvedValue("He wants to lift his spirits.");
    await render(wrap(
      <BookReader book={pdfBook} loadBase64={async () => "JVBERi0xLjQ="}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await screen.findByTestId("reader-surface");
    expect(screen.queryByTestId("tutor-card")).toBeNull();
    const anchor = { top: 0.1, bottom: 0.15, x: 0.6 };
    await sendViewer({ type: "selection", quote: "spleen", before: "Driving off the ", after: ".", page: 1, rects: [], anchor });
    await fireEvent.changeText(screen.getByTestId("highlight-note-input"), "My thought.");
    expect(screen.queryByTestId("highlight-ask")).toBeNull();
    await fireEvent.press(screen.getByTestId("highlight-more"));
    await fireEvent.press(screen.getByTestId("highlight-ask"));
    const explain = await screen.findByText("Explain simply");
    expect(request).not.toHaveBeenCalled();
    await fireEvent.press(explain);
    expect(request).toHaveBeenCalledTimes(1);
    expect(request.mock.calls[0]?.[1]).toMatchObject({
      quote: "spleen", context: "Driving off the spleen.", title: "Moby-Dick", location: "p. 1", word: "",
    });
    await fireEvent.press(await screen.findByText("Add to note…"));
    const load = () => parseShelf(mockStorage.get(shelfKey(pdfBook.fingerprint)) as string);
    const merged = "My thought.\n\nHe wants to lift his spirits.";
    expect(screen.getByTestId("highlight-note-input").props.value).toBe(merged);
    expect(load().notes[0]?.body).toBe("My thought.");
    await fireEvent.press(screen.getByTestId("save-note"));
    await waitFor(() => expect(load().notes[0]?.body).toBe(merged));
    expect(load().notes[0]).toMatchObject({ ai: false });
    expect(load().notes[0]?.provider).toBeUndefined();
    expect(screen.getByLabelText("Edit note")).toBeTruthy();
    expect(screen.getByTestId("highlight-open-notebook")).toBeTruthy();
    expect(screen.queryByTestId("highlight-lookup")).toBeNull();
    expect(screen.queryByTestId("highlight-share-quote")).toBeNull();
    expect(screen.queryByTestId("remove-highlight")).toBeNull();
    const id = load().highlights[0]?.id;
    await sendViewer({ type: "card-position", id, anchor: null });
    expect(screen.getByTestId("highlight-sheet")).toBeTruthy();
    await fireEvent.press(screen.getByLabelText("Close highlight card"));
    expect(screen.queryByTestId("highlight-sheet")).toBeNull();
    await sendViewer({ type: "open-highlight", id, anchor });
    expect(screen.getByTestId("highlight-note-body").props.children).toBe(merged);
    expect(screen.queryByTestId("highlight-note-input")).toBeNull();
    await fireEvent.press(screen.getByLabelText("Edit note"));
    expect(screen.getByTestId("highlight-note-input").props.value).toBe(merged);
    await sendViewer({ type: "open-highlight", id, anchor });
    expect(screen.queryByTestId("highlight-sheet")).toBeNull();
    expect(request).toHaveBeenCalledTimes(1);
  });

  it.each(["save-note", "highlight-sheet-backdrop"])("attributes only a new tutor note on %s", async (action) => {
    mockStorage.set(studio.STUDIO_KEY, "https://studio.example.ts.net:8443");
    jest.spyOn(studio, "studioRequest").mockResolvedValue("A low mood.");
    await render(wrap(
      <BookReader book={pdfBook} loadBase64={async () => "JVBERi0xLjQ="}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await screen.findByTestId("reader-surface");
    await sendViewer({ type: "selection", quote: "spleen", before: "Driving off the ", after: ".", page: 1, rects: [] });
    expect(screen.queryByTestId("highlight-ask")).toBeNull();
    await fireEvent.press(screen.getByTestId("highlight-more"));
    await fireEvent.press(screen.getByTestId("highlight-ask"));
    await fireEvent.press(await screen.findByText("Explain simply"));
    await fireEvent.press(await screen.findByText("Add to note…"));
    const load = () => parseShelf(mockStorage.get(shelfKey(pdfBook.fingerprint)) as string);
    expect(load().notes).toHaveLength(0);
    await fireEvent.changeText(screen.getByTestId("highlight-note-input"), "A low mood. See also chapter 2.");
    await fireEvent.press(screen.getByTestId(action));
    await waitFor(() => expect(load().notes[0]).toMatchObject({
      ai: true, provider: "Mac Studio", quote: "spleen", body: "A low mood. See also chapter 2.",
    }));
    await sendViewer({ type: "selection", quote: "Ishmael", before: "Call me ", after: ".", page: 1, rects: [] });
    await fireEvent.changeText(screen.getByTestId("highlight-note-input"), "New thought.");
    await fireEvent.press(screen.getByTestId("save-note"));
    await waitFor(() => expect(load().notes[1]).toMatchObject({ ai: false, quote: "Ishmael", body: "New thought." }));
    expect(load().notes[1]?.provider).toBeUndefined();
  });

  it("hands off pronunciation to Listen before the word card finishes closing", async () => {
    jest.mocked(AccessibilityInfo.isReduceMotionEnabled).mockResolvedValue(false);
    const completions: (() => void)[] = [];
    jest.spyOn(Animated, "timing").mockImplementation(() => ({
      start: (done) => completions.push(() => done?.({ finished: true })),
      stop: () => undefined, reset: () => undefined,
    }));
    jest.spyOn(globalThis, "fetch").mockResolvedValue({ ok: false } as Response);
    await render(wrap(
      <BookReader book={pdfBook} loadBase64={async () => "JVBERi0xLjQ="}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await screen.findByTestId("reader-surface");
    await sendViewer({ type: "corpus", slices: [{ page: 1, text: "Driving off the spleen." }] });
    await sendViewer({ type: "selection", quote: "spleen", before: "Driving off the ", after: ".", page: 1, rects: [] });
    await fireEvent.press(screen.getByTestId("highlight-lookup"));
    await fireEvent.press(await screen.findByLabelText("Hear spleen"));
    expect(Speech.speak).toHaveBeenCalledTimes(1);
    await fireEvent.press(screen.getByTestId("reader-tool-tts"));
    expect(Speech.stop).toHaveBeenCalledTimes(1);
    expect(Speech.speak).toHaveBeenCalledTimes(2);
    expect(jest.mocked(Speech.stop).mock.invocationCallOrder[0]).toBeLessThan(jest.mocked(Speech.speak).mock.invocationCallOrder[1]);
    await act(async () => completions.forEach((finish) => finish()));
    expect(Speech.stop).toHaveBeenCalledTimes(1);
  });

  it("looks up only the selected word and keeps save, refresh, and undo available", async () => {
    mockStorage.set(studio.STUDIO_KEY, "https://studio.example.ts.net:8443");
    const tutor = jest.spyOn(studio, "studioRequest").mockResolvedValue("Here it means a low mood.");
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
    expect(screen.queryByTestId("tutor-card")).toBeNull();
    await fireEvent.press(screen.getByTestId("highlight-lookup"));
    await screen.findByTestId("lookup-fallback");
    expect(screen.queryByTestId("tutor-card")).toBeNull();
    await fireEvent.press(screen.getByTestId("lookup-refresh"));
    await screen.findByText("Bad temper.");
    expect(request).toHaveBeenCalledTimes(2);
    for (const [url, options] of request.mock.calls) {
      expect(url).toBe("https://api.dictionaryapi.dev/api/v2/entries/en/spleen");
      expect(options?.body).toBeUndefined();
    }
    await fireEvent.press(screen.getByTestId("lookup-ask"));
    const explain = await screen.findByText("Explain simply");
    expect(tutor).not.toHaveBeenCalled();
    await fireEvent.press(explain);
    await screen.findByText("Here it means a low mood.");
    expect(tutor.mock.calls[0]?.[1]).toMatchObject({ word: "spleen", context: "Driving off the spleen." });
    await fireEvent.press(screen.getByLabelText("Close tutor"));
    expect(screen.getByText("Bad temper.")).toBeTruthy();
    expect(request).toHaveBeenCalledTimes(2);
    expect(screen.queryByTestId("lookup-undo-save")).toBeNull();
    await fireEvent.press(screen.getByTestId("lookup-more"));
    expect(screen.getByTestId("lookup-toggle-learned")).toBeTruthy();
    expect(screen.getByTestId("lookup-refresh")).toBeTruthy();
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
    await fireEvent.press(screen.getByTestId("words-share"));
    await fireEvent.press(screen.getByTestId("words-export-md"));
    expect(Share.share).toHaveBeenCalledWith(expect.objectContaining({ title: "Vocabulary.md" }));
    await fireEvent.press(screen.getByTestId("words-share"));
    await fireEvent.press(screen.getByTestId("words-export-csv"));
    expect(Share.share).toHaveBeenCalledWith(expect.objectContaining({ title: "Vocabulary.csv" }));
  });

  it("offers themes without provider settings or API keys", async () => {
    await render(wrap(<SettingsScreen books={[pdfBook]} onBack={() => undefined} />));
    await waitFor(() => expect(screen.getByTestId("settings-screen")).toBeTruthy());

    expect(screen.queryByText(/Ask AI|API key|Default provider/i)).toBeNull();
    await fireEvent.press(screen.getByTestId("settings-theme-dark"));
    await waitFor(() => expect(mockStorage.get("reader.ui.themeMode")).toBe("dark"));
  });
});
