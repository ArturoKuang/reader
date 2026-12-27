import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { AccessibilityInfo, Share } from "react-native";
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
import { ReadingPaper } from "./ReadingPaper";
import { WordsBrowserScreen } from "./WordsBrowserScreen";
import { SettingsScreen } from "./SettingsScreen";
import { ThemeProvider } from "./ThemeProvider";
import { INTRODUCTION_MS } from "./reader/useChrome";
import { helpBlock, helpLabels, sentMessages, shownHelp } from "./testing/viewer";

const mockStorage = new Map<string, string | Promise<string>>();
const injectedScripts: string[] = [];
let webOnMessage: ((event: { nativeEvent: { data: string } }) => void) | null = null;

jest.mock("../reader/bookText");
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
        <AppSettingsProvider><ReadingPaper open>{node}</ReadingPaper></AppSettingsProvider>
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
    jest.spyOn(AccessibilityInfo, "isScreenReaderEnabled").mockResolvedValue(true); // The controls stay.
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
    expect(screen.getByTestId("reader-position")).toHaveStyle({ color: paletteFor("dark").inkSecondary });
    await sendViewer({ type: "ready", format: "pdf" });
    expect(sentMessages(injectedScripts).slice(0, 3)).toMatchObject([
      { type: "set-room", top: 47, bottom: 34, start: 44 }, { type: "set-appearance", appearance: { theme: "quiet" } }, { type: "open-pdf" },
    ]);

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
    expect(sentMessages(injectedScripts).slice(0, 3)).toMatchObject([
      { type: "set-room", start: 0 }, { type: "set-appearance", appearance: { theme: "night" } }, { type: "open-epub" },
    ]);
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

    // The tutor never speaks first.
    expect(sentMessages(injectedScripts).some((message) => message.type === "help")).toBe(false);

    // 1. Find bar
    await fireEvent.press(screen.getByTestId("reader-tool-contents"));
    await fireEvent.press(screen.getByTestId("nav-find"));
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
    await fireEvent.press(screen.getByTestId("reader-tool-contents"));
    await fireEvent.press(screen.getByTestId("nav-toggle-bookmark"));
    expect(screen.getByTestId("nav-sheet")).toBeTruthy();
    expect(screen.getByText("Chapter 1: Loomings")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("nav-tab-marks"));
    await fireEvent.press(screen.getByTestId("nav-mark-set"));
    expect(screen.getByTestId("nav-mark-jump-a")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("nav-sheet-backdrop"));

    // 4. Standalone Page Note
    await fireEvent.press(screen.getByTestId("reader-notes"));
    await fireEvent.press(screen.getByTestId("reader-page-note"));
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

  it("gives the page the screen, and brings the controls back when they are asked for", async () => {
    jest.mocked(AccessibilityInfo.isScreenReaderEnabled).mockResolvedValue(false);
    jest.useFakeTimers();
    try {
      await openBook();
      await sendViewer({ type: "toc", items: [{ id: "c1", label: "Loomings", level: 1, page: 1 }, { id: "c2", label: "The Carpet-Bag", level: 1, page: 7 }] });
      await sendViewer({ type: "location", format: "pdf", page: 1, pageCount: 10 });
      const away = () => screen.queryByTestId("reader-library") === null;
      expect(away()).toBe(false);
      await act(async () => jest.advanceTimersByTime(INTRODUCTION_MS));
      expect(away()).toBe(true);
      await fireEvent.press(screen.getByTestId("reader-show-controls"));
      expect(away()).toBe(false);
      await act(async () => jest.advanceTimersByTime(INTRODUCTION_MS * 2));
      expect(away()).toBe(false); // Only the first time do they leave by themselves.
      await sendViewer({ type: "moved" });
      expect(away()).toBe(true);
      await sendViewer({ type: "tap-center" });
      expect(away()).toBe(false);

      // A jump leaves a way back.
      await fireEvent.press(screen.getByTestId("reader-tool-contents"));
      await fireEvent.press(screen.getByText("The Carpet-Bag"));
      expect(sentMessages(injectedScripts).at(-1)).toEqual({ type: "goto", page: 7 });
      expect(away()).toBe(true);
      await sendViewer({ type: "location", format: "pdf", page: 7, pageCount: 10 });
      await fireEvent.press(screen.getByTestId("reader-way-back"));
      expect(sentMessages(injectedScripts).at(-1)).toMatchObject({ type: "goto", page: 1 });
      expect(screen.queryByTestId("reader-way-back")).toBeNull();
      await sendViewer({ type: "location", format: "pdf", page: 1, pageCount: 10 });

      // The history in the contents knows both places, and stepping through it needs no second way back.
      await sendViewer({ type: "tap-center" });
      await fireEvent.press(screen.getByTestId("reader-tool-contents"));
      await fireEvent.press(screen.getByTestId("reader-history-forward"));
      expect(sentMessages(injectedScripts).at(-1)).toMatchObject({ type: "goto", page: 7 });
      expect(screen.queryByTestId("reader-way-back")).toBeNull();

      await sendViewer({ type: "tap-center" });
      await select("Driving off the spleen.");
      expect(away()).toBe(true);
    } finally {
      jest.useRealTimers();
    }
  });

  it("offers the way back to the book a note led here from", async () => {
    const onBack = jest.fn();
    await render(wrap(
      <BookReader book={pdfBook} loadBase64={async () => "JVBERi0xLjQ="} cameFrom="Anatomy" onBack={onBack} onOpenNotebook={() => undefined} />,
    ));
    await screen.findByTestId("reader-surface");
    await sendViewer({ type: "corpus", slices: [{ page: 1, text: "Driving off the spleen." }] });
    await fireEvent.press(screen.getByText("Back to Anatomy"));
    expect(onBack).toHaveBeenCalledTimes(1);
  });

  it("lists this book's notes and opens one on its line", async () => {
    mockStorage.set(shelfKey(pdfBook.fingerprint), JSON.stringify({ highlights: [], notes: [
      { id: "n_1", page: 4, quote: "driving off", prefix: "", suffix: "", ai: false, scope: "passage", body: "**Why?**\n\nHe goes to sea.", extras: {} },
    ] }));
    await openBook();
    await sendViewer({ type: "location", format: "pdf", page: 1, pageCount: 10 });
    await fireEvent.press(screen.getByTestId("reader-notes"));
    await fireEvent.press(await screen.findByTestId("reader-note-n_1"));
    expect(screen.queryByTestId("notes-sheet")).toBeNull();
    expect(sentMessages(injectedScripts)).toContainEqual(expect.objectContaining({ type: "goto", page: 4 }));
    expect(helpBlock(card(), "yours")).toEqual({ kind: "yours", question: "Why?", body: "He goes to sea." });
    expect(screen.getByTestId("reader-way-back")).toBeTruthy();
  });

  async function openBook(book = pdfBook) {
    await render(wrap(
      <BookReader book={book} loadBase64={async () => "JVBERi0xLjQ="}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await screen.findByTestId("reader-surface");
    await sendViewer({ type: "corpus", slices: [{ page: 1, text: "Driving off the spleen. It is a way I have." }] });
  }

  async function select(quote: string, more: object = {}) {
    const text = "Driving off the spleen. It is a way I have.";
    const at = text.indexOf(quote);
    await sendViewer({
      type: "selection", id: "s1", quote, before: text.slice(0, at), after: text.slice(at + quote.length),
      sentence: "Driving off the spleen.", page: 1, offset: at, rects: [], ...more,
    });
  }

  const press = (act: string, value?: string) => sendViewer({ type: "help-action", id: shownHelp(injectedScripts)?.id, act, value });
  const card = () => shownHelp(injectedScripts);
  const shelf = () => parseShelf(mockStorage.get(shelfKey(pdfBook.fingerprint)) as string ?? null);

  it("asks the tutor only on request, sends only the passage and what is near it, and keeps the reader's own words", async () => {
    const origin = "https://studio.example.ts.net:8443";
    mockStorage.set(studio.STUDIO_KEY, origin);
    const request = jest.spyOn(studio, "studioRequest").mockResolvedValueOnce("> Driving off the spleen\nHe wants to lift his spirits.")
      .mockResolvedValueOnce("Going to sea.\n\n> It is a way I have");
    await openBook();
    await select("Driving off the spleen. It is a way I have.");
    expect(card()).toMatchObject({ offer: true, size: "sentence" });
    expect(request).not.toHaveBeenCalled();
    await press("start");
    await waitFor(() => expect(helpBlock(card(), "piece")).toEqual({ kind: "piece", quote: "Driving off the spleen", plain: "He wants to lift his spirits." }));
    expect(request.mock.calls[0]?.slice(0, 2)).toEqual([origin, expect.objectContaining({
      quote: "Driving off the spleen. It is a way I have.", context: "Driving off the spleen. It is a way I have.", title: "Moby-Dick", location: "p. 1", word: "",
    })]);
    await press("ask");
    await press("send", "What does he do instead?");
    await waitFor(() => expect(helpBlock(card(), "turn")).toMatchObject({ text: "Going to sea.", source: "It is a way I have", beyond: false }));
    expect(shelf()).toMatchObject({ highlights: [], notes: [] });

    await press("write");
    expect(helpBlock(card(), "write")).toMatchObject({ question: "What does he do instead?", words: "" });
    expect(helpBlock(card(), "piece")).toBeUndefined();
    await sendViewer({ type: "help-draft", id: "s1", question: "What does he do instead?", words: "He goes to sea." });
    await press("compare");
    expect(helpBlock(card(), "check")?.items).toHaveLength(1);
    await press("keep");
    expect(card()).toBeNull();
    await waitFor(() => expect(shelf().notes).toHaveLength(1));
    const [note] = shelf().notes;
    expect(note).toMatchObject({ body: "**What does he do instead?**\n\nHe goes to sea.", ai: false, page: 1 });
    expect(note?.provider).toBeUndefined();

    await select("Driving off the spleen. It is a way I have.", { id: "s2" });
    await press("start");
    expect(helpBlock(card(), "piece")).toBeDefined();
    expect(request).toHaveBeenCalledTimes(2);
  });

  it("shows the reader's own earlier note before any help, and opens it", async () => {
    const elsewhere = { id: "n_old", mark: "n_old", book: "sha256:other", bookTitle: "Anatomy", path: "Anatomy.pdf", quote: "the spleen breeds melancholy", body: "The spleen was thought the seat of low moods.", updated: "2026-01-01", page: 12 };
    const onOpenNote = jest.fn();
    await render(wrap(
      <BookReader book={pdfBook} loadBase64={async () => "JVBERi0xLjQ="} loadNotes={async () => [elsewhere]} onOpenNote={onOpenNote}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await screen.findByTestId("reader-surface");
    await select("spleen");
    await waitFor(() => expect(helpBlock(card(), "mine")).toMatchObject({ id: "n_old", text: "The spleen was thought the seat of low moods." }));
    await press("peek", "n_old");
    expect(screen.getByText("The spleen was thought the seat of low moods.")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("note-peek-open"));
    expect(onOpenNote).toHaveBeenCalledWith("sha256:other", { highlightId: "n_old" });
  });

  it("connects a note to one in another book, keeps the link when it is edited, and follows it", async () => {
    const elsewhere = { id: "n_old", mark: "n_old", book: "sha256:other", bookTitle: "Anatomy", path: "Anatomy.pdf", quote: "the spleen", body: "The seat of low moods.", updated: "2026-01-01" };
    const loadNotes = async () => [elsewhere];
    mockStorage.set(shelfKey(pdfBook.fingerprint), JSON.stringify({ highlights: [], notes: [
      { id: "n_1", page: 1, quote: "driving off", prefix: "", suffix: "", ai: false, scope: "passage", body: "**Why?**\n\nHe goes to sea.", extras: {} },
    ] }));
    const onOpenNote = jest.fn();
    await render(wrap(
      <BookReader book={pdfBook} loadBase64={async () => "JVBERi0xLjQ="} loadNotes={loadNotes} onOpenNote={onOpenNote}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await screen.findByTestId("reader-surface");
    await sendViewer({ type: "open-highlight", id: "n_1" });
    expect(helpLabels(card()).slice(0, 3)).toEqual(["Edit", "Connect", "Delete"]);
    await press("connect");
    expect(await screen.findByText("Anatomy")).toBeTruthy();
    await fireEvent.changeText(screen.getByTestId("connect-search"), "whales");
    expect(screen.getByText("No note has those words.")).toBeTruthy();
    await fireEvent.changeText(screen.getByTestId("connect-search"), "MOODS");
    await fireEvent.press(screen.getByTestId("connect-note"));
    expect(await screen.findByText("Connected. Tap to disconnect.")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("connect-sheet-close"));
    const link = "↔ [The seat of low moods.](reader://open?path=Anatomy.pdf&id=n_old&fp=sha256%3Aother)";
    await waitFor(() => expect(shelf().notes[0]?.body).toBe(`**Why?**\n\nHe goes to sea.\n\n${link}`));
    expect(helpBlock(card(), "yours")).toEqual({ kind: "yours", question: "Why?", body: "He goes to sea." });
    expect(helpBlock(card(), "mine")).toMatchObject({ id: "n_old", reason: "Connected · Anatomy" });

    await press("edit");
    await sendViewer({ type: "help-draft", id: card()!.id, question: "Why?", words: "To feel better." });
    await press("keep");
    await waitFor(() => expect(shelf().notes[0]?.body).toBe(`**Why?**\n\nTo feel better.\n\n${link}`));
    await sendViewer({ type: "open-highlight", id: "n_1" });
    await waitFor(() => expect(helpBlock(card(), "mine")).toBeDefined());
    await press("peek", "n_old");
    await waitFor(() => expect(screen.getByTestId("note-peek-connected")).toBeTruthy());
    await fireEvent.press(screen.getByTestId("note-peek-connected"));
    expect(screen.getByText("Go to this line")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("note-peek-back"));
    await fireEvent.press(screen.getByTestId("note-peek-open"));
    expect(onOpenNote).toHaveBeenCalledWith("sha256:other", { highlightId: "n_old" });
  });

  it("marks where an earlier note comes up again, and hides the mark while listening", async () => {
    const elsewhere = { id: "n_old", mark: "n_old", book: "sha256:other", bookTitle: "Anatomy", path: "Anatomy.pdf", quote: "the spleen breeds melancholy", body: "The spleen was the seat of melancholy.", updated: "2026-01-01" };
    const loadNotes = async () => [elsewhere];
    await render(wrap(
      <BookReader book={pdfBook} loadBase64={async () => "JVBERi0xLjQ="} loadNotes={loadNotes}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await screen.findByTestId("reader-surface");
    await sendViewer({ type: "corpus", slices: [{ page: 1, section: "Page 1", text: "Call me Ishmael and nothing more.It is a way I have of driving off the spleen.",
      playbackText: "Call me Ishmael and nothing more.\nIt is a way I have of driving off the spleen." }] });
    const echoes = () => sentMessages(injectedScripts).flatMap((message) => (message.type === "restore" ? message.highlights : [])).filter((mark) => mark.look === "echo");
    await waitFor(() => expect(echoes()).toHaveLength(1), { timeout: 4000 });
    const [echo] = echoes();
    expect(echo).toMatchObject({ page: 1, quote: "It is a way I have of driving off the spleen." });
    await sendViewer({ type: "open-highlight", id: echo!.id });
    expect(screen.getByText("The spleen was the seat of melancholy.")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("note-peek-sheet-close"));

    await fireEvent.press(screen.getByTestId("reader-tool-tts"));
    expect(sentMessages(injectedScripts)).toContainEqual({ type: "hide-echoes", hidden: true });
    await sendViewer({ type: "open-highlight", id: echo!.id });
    expect(screen.queryByTestId("note-peek-sheet")).toBeNull();
    await fireEvent.press(screen.getByTestId("tts-close"));
    expect(sentMessages(injectedScripts).at(-1)).toEqual({ type: "hide-echoes", hidden: false });
  });

  it("stops saying a word before Listen starts", async () => {
    jest.spyOn(globalThis, "fetch").mockResolvedValue({
      ok: true, json: async () => [{ meanings: [{ definitions: [{ definition: "Bad temper." }] }] }],
    } as Response);
    await openBook();
    await select("spleen");
    await press("start");
    await waitFor(() => expect(helpBlock(card(), "gloss")).toBeDefined());
    await press("say");
    await waitFor(() => expect(Speech.speak).toHaveBeenCalledTimes(1));
    await fireEvent.press(screen.getByTestId("reader-tool-tts"));
    await waitFor(() => expect(Speech.speak).toHaveBeenCalledTimes(2));
    expect(Speech.stop).toHaveBeenCalled();
    expect(jest.mocked(Speech.stop).mock.invocationCallOrder[0]).toBeLessThan(jest.mocked(Speech.speak).mock.invocationCallOrder[1]!);
  });

  it("looks up only the selected word, and saves it only when asked, with Undo", async () => {
    mockStorage.set(studio.STUDIO_KEY, "https://studio.example.ts.net:8443");
    const tutor = jest.spyOn(studio, "studioRequest").mockResolvedValue("Here it means a low mood.");
    const request = jest.spyOn(globalThis, "fetch").mockResolvedValue({
      ok: true, json: async () => [{ meanings: [{ partOfSpeech: "noun", definitions: [{ definition: "Bad temper." }] }] }],
    } as Response);
    await openBook();
    await select("spleen");
    expect(request).not.toHaveBeenCalled();
    await press("start");
    await waitFor(() => expect(helpBlock(card(), "gloss")).toMatchObject({ word: "spleen", meaning: "Bad temper.", here: "Here it means a low mood." }));
    for (const [url, options] of request.mock.calls) {
      expect(url).toBe("https://api.dictionaryapi.dev/api/v2/entries/en/spleen");
      expect(options?.body).toBeUndefined();
    }
    expect(tutor.mock.calls[0]?.[1]).toMatchObject({ word: "spleen", context: "Driving off the spleen. It is a way I have." });
    expect(helpLabels(card())).toEqual(["Keep meaning", "Ask"]);
    expect(shelf().words ?? []).toEqual([]);
    await press("keep-word");
    await waitFor(() => expect(shelf().words).toMatchObject([
      { id: "w_spleen", word: "spleen", definition: "Bad temper.", explanation: "Here it means a low mood.", lookups: [{ sentence: "Driving off the spleen.", page: 1 }] },
    ]));
    expect(screen.getByText("Kept “spleen”")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("undo-action"));
    await waitFor(() => expect(shelf().words).toEqual([]));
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
