import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { Linking } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { clearViewerPerfMarks, recentViewerPerfMarks } from "../reader/perfMarks";
import { AppSettingsProvider } from "./AppSettingsProvider";
import { BookReader } from "./BookReader";

const injectedScripts: string[] = [];
let webOnMessage: ((event: { nativeEvent: { data: string } }) => void) | null = null;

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
    getItem: jest.fn(async () => null),
    setItem: jest.fn(async () => undefined),
  },
}));

let mockController: object | null = null;
jest.mock("./sync/SyncProvider", () => ({
  useSync: () => mockController,
}));

const sampleBook: LibraryBook = {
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

describe("BookReader debug test/select deep link & perf mark handling", () => {
  const originalDev = (globalThis as { __DEV__?: boolean }).__DEV__;

  beforeEach(() => {
    injectedScripts.length = 0;
    webOnMessage = null;
    clearViewerPerfMarks();
  });

  afterEach(() => {
    (globalThis as { __DEV__?: boolean }).__DEV__ = originalDev;
    mockController = null;
    jest.clearAllMocks();
    jest.restoreAllMocks();
  });

  it.each([null, 2])("waits for the resume decision before accepting the first PDF page (remote page %s)", async (remote) => {
    let resolve!: (value: unknown) => void;
    const pending = new Promise((done) => { resolve = done; });
    const updatePosition = jest.fn();
    mockController = {
      mergeShelf: (shelf: unknown) => shelf,
      status: { state: "unpaired" },
      openBook: () => pending,
      updatePosition,
    };
    const rendered = await render(wrap(
      <BookReader book={sampleBook} loadBase64={async () => "JVBERi0xLjQK"}
        onBack={() => undefined} onOpenNotebook={() => undefined} />,
    ));
    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    await act(async () => {
      for (const message of [
        { type: "corpus", slices: [{ page: 1, section: "Page 1", text: "Call me Ishmael." }] },
        { type: "location", format: "pdf", page: 1, pageCount: 2 },
      ]) webOnMessage?.({ nativeEvent: { data: JSON.stringify(message) } });
    });
    expect(updatePosition).not.toHaveBeenCalled();
    await act(async () => { resolve(remote ? { locator: { format: "pdf", page: remote } } : null); });
    if (remote) {
      expect(updatePosition).not.toHaveBeenCalled();
      await act(async () => {
        const data = JSON.stringify({ type: "location", format: "pdf", page: remote, pageCount: 2 });
        webOnMessage?.({ nativeEvent: { data } });
      });
    }
    const page = remote ?? 1;
    expect(screen.getByText("p. " + page + " of 2")).toBeTruthy();
    expect(updatePosition).toHaveBeenCalledWith(sampleBook.fingerprint, { format: "pdf", page });
    await rendered.unmount();
  });

  it("handles readersync://test/select in __DEV__, opens the real highlight sheet, and records perf marks", async () => {
    (globalThis as { __DEV__?: boolean }).__DEV__ = true;
    let urlHandler: ((event: { url: string }) => void) | null = null;
    const removeSpy = jest.fn();
    jest.spyOn(Linking, "addEventListener").mockImplementation((_type, handler) => {
      urlHandler = handler as (event: { url: string }) => void;
      return { remove: removeSpy } as ReturnType<typeof Linking.addEventListener>;
    });

    const rendered = await render(
      wrap(
        <BookReader
          book={sampleBook}
          loadBase64={async () => "JVBERi0xLjQK"}
          onBack={() => undefined}
          onOpenNotebook={() => undefined}
        />,
      ),
    );

    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    expect(urlHandler).not.toBeNull();

    // Send a deep link before corpus arrives — it must queue and dispatch once corpus arrives.
    await act(async () => {
      urlHandler?.({ url: "readersync://test/select?quote=Ishmael&occurrence=2&prefix=Call%20me%20" });
    });
    expect(injectedScripts.some((script) => script.includes("select-quote"))).toBe(false);

    // Emit viewer perf mark + corpus ready.
    await act(async () => {
      webOnMessage?.({
        nativeEvent: {
          data: JSON.stringify({
            type: "perf",
            mark: "open-to-first-render",
            format: "pdf",
            durationMs: 18.4,
            pageCount: 2,
          }),
        },
      });
      webOnMessage?.({
        nativeEvent: {
          data: JSON.stringify({
            type: "corpus",
            slices: [{ page: 1, section: "Page 1", text: "Call me Ishmael." }],
          }),
        },
      });
    });

    const selectScript = injectedScripts.find((script) => script.includes("select-quote"));
    expect(selectScript).toBeDefined();
    expect(selectScript).toContain("Ishmael");
    expect(selectScript).toContain('\\"occurrence\\":2');

    expect(recentViewerPerfMarks()).toHaveLength(1);
    expect(recentViewerPerfMarks()[0]).toMatchObject({
      mark: "open-to-first-render",
      format: "pdf",
      bookId: "library-pdf",
      durationMs: 18.4,
      pageCount: 2,
    });

    // Simulate viewer responding with the selection event — real highlight sheet must appear.
    await act(async () => {
      webOnMessage?.({
        nativeEvent: {
          data: JSON.stringify({
            type: "selection",
            quote: "Ishmael",
            before: "Call me ",
            after: ".",
            page: 1,
            section: "Page 1",
            rects: [[10, 20, 60, 32]],
          }),
        },
      });
    });

    await waitFor(() => expect(screen.getByTestId("highlight-sheet")).toBeTruthy());
    for (let color = 1; color <= 6; color += 1) {
      expect(screen.getByTestId(`highlight-color-${color}`)).toBeTruthy();
    }
    expect(screen.getByTestId("highlight-note-input")).toBeTruthy();
    expect(screen.getByTestId("highlight-lookup")).toBeTruthy();
    expect(screen.queryByTestId("remove-highlight")).toBeNull();
    await fireEvent.changeText(screen.getByTestId("highlight-note-input"), "A first impression");
    expect(screen.getByTestId("save-note")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("highlight-more"));
    expect(screen.getByTestId("remove-highlight")).toBeTruthy();

    await rendered.unmount();
    expect(removeSpy).toHaveBeenCalledTimes(1);
  });

  it("ignores readersync://test/select completely in Release builds (!__DEV__)", async () => {
    (globalThis as { __DEV__?: boolean }).__DEV__ = false;
    const addListenerSpy = jest.spyOn(Linking, "addEventListener");

    const rendered = await render(
      wrap(
        <BookReader
          book={sampleBook}
          loadBase64={async () => "JVBERi0xLjQK"}
          onBack={() => undefined}
          onOpenNotebook={() => undefined}
        />,
      ),
    );

    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    expect(addListenerSpy).not.toHaveBeenCalled();

    await rendered.unmount();
  });

  it("still dispatches test/select after a parent rerender changes only loadBase64 identity", async () => {
    (globalThis as { __DEV__?: boolean }).__DEV__ = true;
    let urlHandler: ((event: { url: string }) => void) | null = null;
    jest.spyOn(Linking, "addEventListener").mockImplementation((_type, handler) => {
      urlHandler = handler as (event: { url: string }) => void;
      return { remove: jest.fn() } as ReturnType<typeof Linking.addEventListener>;
    });

    const firstLoad = jest.fn(async () => "JVBERi0xLjQK");
    const rendered = await render(
      wrap(
        <BookReader
          book={sampleBook}
          loadBase64={firstLoad}
          onBack={() => undefined}
          onOpenNotebook={() => undefined}
        />,
      ),
    );

    await waitFor(() => expect(screen.getByTestId("reader-surface")).toBeTruthy());
    await act(async () => {
      webOnMessage?.({
        nativeEvent: {
          data: JSON.stringify({
            type: "corpus",
            slices: [{ page: 1, section: "Page 1", text: "Call me Ishmael." }],
          }),
        },
      });
    });
    expect(firstLoad).toHaveBeenCalledTimes(1);

    // AppShell used to pass a new loadBase64 on every render (and whenever sync
    // status changed). Reloading the book reset corpusReady and dropped the hook.
    const secondLoad = jest.fn(async () => "JVBERi0xLjQK");
    await rendered.rerender(
      wrap(
        <BookReader
          book={sampleBook}
          loadBase64={secondLoad}
          onBack={() => undefined}
          onOpenNotebook={() => undefined}
        />,
      ),
    );
    // BookReader awaits several promises before it calls loadBase64, so one
    // microtask is not enough to observe a reload. Drain the macrotask queue
    // repeatedly; without the fix secondLoad is called inside this window.
    await act(async () => {
      for (let i = 0; i < 25; i += 1) {
        await new Promise<void>((resolve) => setTimeout(resolve, 0));
      }
    });
    expect(secondLoad).not.toHaveBeenCalled();
    expect(firstLoad).toHaveBeenCalledTimes(1);

    await act(async () => {
      urlHandler?.({ url: "readersync://test/select?quote=Ishmael&occurrence=1" });
    });
    await waitFor(() =>
      expect(injectedScripts.some((script) => script.includes("select-quote"))).toBe(true),
    );
    const selectScript = injectedScripts.find((script) => script.includes("select-quote"));
    expect(selectScript).toContain("Ishmael");

    await rendered.unmount();
  });
});
