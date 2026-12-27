import { afterEach, describe, expect, it, jest } from "@jest/globals";
import { act, render, waitFor } from "@testing-library/react-native";
import type { ReactElement } from "react";
import { AppState, BackHandler, Linking } from "react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { FakeClock, type Clock, type TimerHandle } from "../sync/clock";
import { MemoryCredentialStore } from "../sync/credentials";
import { SyncEngine } from "../sync/engine";
import { MockSyncServer } from "../../test-support/sync-mock/server";
import { MemorySyncStorage } from "../sync/storage";
import { SyncProvider } from "./sync/SyncProvider";
import { SyncSheet, SyncStatusChip } from "./sync/SyncStatusChip";
import { HttpTransport } from "../sync/transport";
import { unpairedStatus } from "../sync/controller";
import { AppShell } from "./AppShell";
import { AppSettingsProvider } from "./AppSettingsProvider";
import { BookReader } from "./BookReader";
import { LibraryScreen } from "./LibraryScreen";
import { NotebookScreen } from "./NotebookScreen";
import { NotesScreen } from "./NotesScreen";
import { SearchScreen } from "./SearchScreen";

jest.mock("../reader/bookText");
jest.mock("react-native-webview", () => {
  const React = jest.requireActual<typeof import("react")>("react");
  const { View } = jest.requireActual<typeof import("react-native")>("react-native");
  const MockWebView = React.forwardRef(function MockWebView(
    props: { testID?: string },
    ref: React.ForwardedRef<{ injectJavaScript: () => void }>,
  ) {
    React.useImperativeHandle(ref, () => ({ injectJavaScript: () => undefined }));
    return React.createElement(View, { testID: props.testID });
  });
  return { __esModule: true, default: MockWebView };
});

jest.mock("expo-crypto", () => ({
  getRandomBytes: (count: number) => new Uint8Array(count).fill(7),
}));

jest.mock("../reader/samples", () => ({
  pdfModule: 1,
  epubModule: 2,
  pdfBook: { fingerprint: "sha256:" + "aa".repeat(32), docId: "sample-pdf" },
  epubBook: { fingerprint: "sha256:" + "bb".repeat(32), docId: "sample-epub" },
  sampleTitles: { pdf: "Moby-Dick (Sample)", epub: "Moby-Dick EPUB (Sample)" },
  sampleFilenames: { pdf: "ishmael-pdf.pdf", epub: "ishmael-epub.epub" },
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
  readAssetBase64: async () => "JVBERi0xLjQK",
}));

jest.mock("../reader/bookCache", () => ({
  cachedShaSet: () => new Set<string>(),
  isBookCached: () => true,
  readCachedBookBase64: async () => "JVBERi0xLjQK",
  writeCachedBook: async () => undefined,
}));

jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: jest.fn(async () => null),
    setItem: jest.fn(async () => undefined),
  },
}));

jest.mock("../sync/credentials", () => {
  const actual = jest.requireActual<typeof import("../sync/credentials")>("../sync/credentials");
  return {
    ...actual,
    createSecureCredentialStore: () => new actual.MemoryCredentialStore(),
  };
});

jest.mock("../sync/asyncStorage", () => {
  const storage = jest.requireActual<typeof import("../sync/storage")>("../sync/storage");
  return {
    createAsyncSyncStorage: () => new storage.MemorySyncStorage(),
  };
});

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

class TrackingClock implements Clock {
  private readonly inner = new FakeClock();
  private active = 0;

  activeTimers(): number {
    return this.active;
  }

  now(): number {
    return this.inner.now();
  }

  iso(): string {
    return this.inner.iso();
  }

  setTimeout(fn: () => void | Promise<void>, ms: number): TimerHandle {
    this.active += 1;
    let settled = false;
    const handle = this.inner.setTimeout(async () => {
      if (!settled) {
        settled = true;
        this.active -= 1;
      }
      await fn();
    }, ms);
    return {
      cancel: () => {
        if (!settled) {
          settled = true;
          this.active -= 1;
        }
        handle.cancel();
      },
    };
  }
}

function createTimerTracker() {
  const realSetTimeout = globalThis.setTimeout;
  const realClearTimeout = globalThis.clearTimeout;
  const realSetInterval = globalThis.setInterval;
  const realClearInterval = globalThis.clearInterval;
  const activeTimeouts = new Set<ReturnType<typeof setTimeout>>();
  const activeIntervals = new Set<ReturnType<typeof setInterval>>();

  const timeoutSpy = jest.spyOn(globalThis, "setTimeout").mockImplementation(((
    callback: (...args: unknown[]) => void,
    ms?: number,
    ...args: unknown[]
  ) => {
    const handle = realSetTimeout(() => {
      activeTimeouts.delete(handle);
      callback(...args);
    }, ms);
    activeTimeouts.add(handle);
    return handle;
  }) as typeof setTimeout);

  const clearTimeoutSpy = jest.spyOn(globalThis, "clearTimeout").mockImplementation(((
    handle?: ReturnType<typeof setTimeout>,
  ) => {
    if (handle !== undefined) activeTimeouts.delete(handle);
    return realClearTimeout(handle);
  }) as typeof clearTimeout);

  const intervalSpy = jest.spyOn(globalThis, "setInterval").mockImplementation(((
    callback: (...args: unknown[]) => void,
    ms?: number,
    ...args: unknown[]
  ) => {
    const handle = realSetInterval(callback, ms, ...args);
    activeIntervals.add(handle);
    return handle;
  }) as typeof setInterval);

  const clearIntervalSpy = jest.spyOn(globalThis, "clearInterval").mockImplementation(((
    handle?: ReturnType<typeof setInterval>,
  ) => {
    if (handle !== undefined) activeIntervals.delete(handle);
    return realClearInterval(handle);
  }) as typeof clearInterval);

  return {
    activeCount: () => activeTimeouts.size + activeIntervals.size,
    restore: () => {
      for (const id of activeTimeouts) realClearTimeout(id);
      for (const id of activeIntervals) realClearInterval(id);
      activeTimeouts.clear();
      activeIntervals.clear();
      timeoutSpy.mockRestore();
      clearTimeoutSpy.mockRestore();
      intervalSpy.mockRestore();
      clearIntervalSpy.mockRestore();
    },
  };
}

describe("C9.4 phone memory and listener leak checks", () => {
  afterEach(() => {
    jest.clearAllMocks();
    jest.restoreAllMocks();
  });

  it("subscribing and unsubscribing from SyncEngine and calling stop() leaves zero listeners and zero pending timers", async () => {
    const server = new MockSyncServer({
      serverId: "srv_leak_test",
      now: () => "2026-11-28T00:00:00.000Z",
    });
    const clock = new TrackingClock();
    const session = { baseUrl: null as string | null, credential: null as string | null };
    const transport = new HttpTransport({
      baseUrl: () => session.baseUrl,
      credential: () => session.credential,
      fetchImpl: (input, init) => server.fetch(String(input), init, { loopback: true }),
    });
    const engine = new SyncEngine({
      transport,
      storage: new MemorySyncStorage(),
      credentials: new MemoryCredentialStore(),
      clock,
      device: { deviceId: "dev_phone_leak", name: "Phone", platform: "android", appVersion: "1.0.0" },
      session,
    });

    const calls: number[] = [];
    const unsub1 = engine.subscribe(() => calls.push(1));
    const unsub2 = engine.subscribe(() => calls.push(2));

    await engine.start();
    server.issueToken("tok_leak", "phone");
    const qr =
      "readersync://pair?v=2&url=" +
      encodeURIComponent("http://127.0.0.1:8789/v1/reader") +
      "&token=tok_leak&server=srv_leak_test";
    await engine.pair(qr);
    await engine.onForeground();

    // Schedule both pull timer and position debounce timer.
    engine.updatePosition(sampleBook.fingerprint, { format: "pdf", page: 2 });
    expect(clock.activeTimers()).toBeGreaterThan(0);

    const callsBeforeUnsub = calls.length;
    expect(callsBeforeUnsub).toBeGreaterThan(0);

    // Unsubscribe both listeners and stop engine.
    unsub1();
    unsub2();
    engine.stop();

    // Zero timers remain scheduled.
    expect(clock.activeTimers()).toBe(0);

    // Further state transitions must not invoke unsubscribed listeners.
    await engine.unpair();
    expect(calls.length).toBe(callsBeforeUnsub);
    expect(clock.activeTimers()).toBe(0);
  });

  it("mounting and unmounting SyncProvider cleans up Linking and AppState subscriptions and leaves zero dangling timers", async () => {
    const timers = createTimerTracker();
    let activeLinking = 0;
    let activeAppState = 0;

    jest.spyOn(Linking, "getInitialURL").mockResolvedValue(null);
    jest.spyOn(Linking, "addEventListener").mockImplementation(() => {
      activeLinking += 1;
      return {
        remove: () => {
          activeLinking -= 1;
        },
      } as ReturnType<typeof Linking.addEventListener>;
    });
    jest.spyOn(AppState, "addEventListener").mockImplementation(() => {
      activeAppState += 1;
      return {
        remove: () => {
          activeAppState -= 1;
        },
      } as ReturnType<typeof AppState.addEventListener>;
    });

    try {
      const rendered = await render(
        wrap(
          <SyncProvider>
            <AppShell />
          </SyncProvider>,
        ),
      );
      await act(async () => {
        await Promise.resolve();
      });

      expect(activeLinking).toBeGreaterThan(0);
      expect(activeAppState).toBeGreaterThan(0);

      await rendered.unmount();
      await act(async () => {
        await Promise.resolve();
      });

      expect(activeLinking).toBe(0);
      expect(activeAppState).toBe(0);
      expect(timers.activeCount()).toBe(0);
    } finally {
      timers.restore();
    }
  });

  it("mounting and unmounting every main screen leaves zero native listeners and zero dangling timers", async () => {
    const timers = createTimerTracker();
    let activeBack = 0;
    let activeLinking = 0;
    let activeAppState = 0;

    jest.spyOn(BackHandler, "addEventListener").mockImplementation(() => {
      activeBack += 1;
      return {
        remove: () => {
          activeBack -= 1;
        },
      } as ReturnType<typeof BackHandler.addEventListener>;
    });
    jest.spyOn(Linking, "addEventListener").mockImplementation(() => {
      activeLinking += 1;
      return {
        remove: () => {
          activeLinking -= 1;
        },
      } as ReturnType<typeof Linking.addEventListener>;
    });
    jest.spyOn(AppState, "addEventListener").mockImplementation(() => {
      activeAppState += 1;
      return {
        remove: () => {
          activeAppState -= 1;
        },
      } as ReturnType<typeof AppState.addEventListener>;
    });

    const screens: { name: string; element: ReactElement }[] = [
      {
        name: "LibraryScreen",
        element: <LibraryScreen onOpenBook={() => undefined} />,
      },
      {
        name: "BookReader",
        element: (
          <BookReader
            book={sampleBook}
            loadBase64={async () => "JVBERi0xLjQK"}
            onBack={() => undefined}
            onOpenNotebook={() => undefined}
          />
        ),
      },
      {
        name: "NotebookScreen",
        element: <NotebookScreen book={sampleBook} onBack={() => undefined} onJump={() => undefined} />,
      },
      {
        name: "NotesScreen",
        element: <NotesScreen books={[sampleBook]} active onOpen={() => undefined} onOpenWords={() => undefined} />,
      },
      {
        name: "SearchScreen",
        element: <SearchScreen books={[sampleBook]} active onCancel={() => undefined} onOpen={() => undefined} onOpenNote={() => undefined} />,
      },
      {
        name: "Sync",
        element: <><SyncStatusChip status={unpairedStatus} /><SyncSheet visible onClose={() => undefined} status={unpairedStatus} conflicts={[]} /></>,
      },
      {
        name: "AppShell",
        element: <AppShell />,
      },
    ];

    try {
      for (const entry of screens) {
        const mounted = await render(wrap(entry.element));
        await waitFor(() => expect(mounted.toJSON()).not.toBeNull());
        await mounted.unmount();
        await act(async () => {
          await Promise.resolve();
        });
        expect({
          screen: entry.name,
          activeBack,
          activeLinking,
          activeAppState,
          timers: timers.activeCount(),
        }).toEqual({
          screen: entry.name,
          activeBack: 0,
          activeLinking: 0,
          activeAppState: 0,
          timers: 0,
        });
      }
    } finally {
      timers.restore();
    }
  });
});
