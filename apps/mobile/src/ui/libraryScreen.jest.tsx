import { afterEach, describe, expect, it, jest } from "@jest/globals";
import type { ReactElement } from "react";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import * as DocumentPicker from "expo-document-picker";
import { SafeAreaProvider } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { DAY_SECONDS, initialCard } from "../notebook/fsrs";
import { cardKey } from "../notebook/learningStore";
import { shelfKey } from "../shared/shelf";
import { unpairedStatus } from "../sync/controller";
import type { ReadElsewhere } from "../sync/engine";
import { LibraryScreen } from "./LibraryScreen";

const longTitle =
  "A very long book title that should wrap onto two lines and then ellipsize at the tail when it keeps going";

const mockStore = new Map<string, string>();
const mockCached = new Set<string>();
jest.mock("../reader/bookText");
jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: jest.fn(async (key: string) => mockStore.get(key) ?? null),
    setItem: jest.fn(async () => undefined),
  },
}));

const mockSyncState: {
  current: {
    status: typeof unpairedStatus;
    isPaired: boolean;
    books: readonly never[];
    uploads: Record<string, never>;
    conflicts: readonly never[];
    pairingError: null;
    mergeShelf: (shelf: unknown) => unknown;
    recordsFor: () => readonly never[];
    readElsewhere?: (bookId: string) => ReadElsewhere | null;
    importBook: jest.Mock<
      (prepared: { sha256: string }) => Promise<{ bookId: string; existing: boolean }>
    >;
  } | null;
} = { current: null };

const mockReadIncomingBytes = jest.fn<(uri: string) => Promise<Uint8Array>>();
const mockWriteAddedBook = jest.fn<() => Promise<void>>(async () => undefined);
const mockDiscardIncomingCopy = jest.fn<(uri: string) => void>();

jest.mock("./sync/SyncProvider", () => ({
  useSync: () => mockSyncState.current,
}));

jest.mock("../reader/bookCache", () => ({
  cachedShaSet: () => mockCached,
  readIncomingBytes: (uri: string) => mockReadIncomingBytes(uri),
  writeAddedBook: () => mockWriteAddedBook(),
  discardIncomingCopy: (uri: string) => mockDiscardIncomingCopy(uri),
}));

jest.mock("expo-document-picker", () => ({
  getDocumentAsync: jest.fn(async () => ({ canceled: true, assets: null })),
}));

jest.mock("../library/samples", () => ({
  sampleBooks: [
    {
      title:
        "A very long book title that should wrap onto two lines and then ellipsize at the tail when it keeps going",
      format: "pdf",
      fingerprint: "fp-long",
      sha256: "ab".repeat(32),
      size: 100,
      filename: "long.pdf",
      testID: "library-long-title",
    },
    {
      title: "A Field Guide to Gravity",
      format: "markdown",
      fingerprint: "fp-guide",
      sha256: "cd".repeat(32),
      size: 120,
      filename: "gravity.md",
      testID: "library-guide",
    },
  ],
}));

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

describe("library book titles", () => {
  it("clamps long titles to two lines with a tail ellipsis", async () => {
    await render(wrap(<LibraryScreen onOpenBook={() => undefined} />));
    await waitFor(() => expect(screen.getByTestId("library-long-title")).toBeTruthy());
    const title = screen.getByText(longTitle);
    expect(title.props.numberOfLines).toBe(2);
    expect(title.props.ellipsizeMode).toBe("tail");
  });
});

describe("add book", () => {
  it("offers an accessible Add book button with a 44pt target", async () => {
    await render(wrap(<LibraryScreen onOpenBook={() => undefined} />));
    const button = await screen.findByRole("button", { name: "Add book" });
    expect(button).toBeTruthy();
    expect(screen.getByTestId("library-add-book")).toHaveStyle({ width: 48, height: 48 });
  });
});

describe("what the library shows", () => {
  afterEach(() => {
    mockSyncState.current = null;
    mockCached.clear();
    mockStore.clear();
  });

  it("keeps books and a path to retry Review when its count is unavailable", async () => {
    mockStore.set("reader.learning.v1", "{broken");
    const launch = jest.fn<(books: readonly LibraryBook[]) => void>();
    await render(wrap(<LibraryScreen onOpenBook={() => undefined} onOpenReview={launch} />));
    await fireEvent.press(await screen.findByLabelText("Review"));
    expect(launch.mock.calls[0]?.[0].some((book) => book.fingerprint === "fp-guide")).toBe(true);
    expect(mockStore.get("reader.learning.v1")).toBe("{broken");
  });

  it("shows due items and books together from one read, even when a parent changes its callbacks", async () => {
    const get = jest.mocked(AsyncStorage.getItem);
    get.mockClear();
    const note = {
      id: "n1", quote: "The Moon is falling too.", body: "It misses the Earth.",
      prefix: "", suffix: "", page: 1, ai: false, scope: "passage", extras: {},
    };
    mockStore.set(shelfKey("fp-guide"), JSON.stringify({ lastColor: 1, notes: [note], highlights: [] }));
    const card = initialCard(note.id, "note", Date.now() / 1_000 - 4 * DAY_SECONDS);
    mockStore.set("reader.learning.v1", JSON.stringify({ [cardKey("fp-guide", note.id)]: card }));
    const launch = jest.fn<(books: readonly LibraryBook[]) => void>();
    const page = (active: boolean) => wrap(<LibraryScreen active={active}
      onOpenBook={() => undefined} onOpenReview={(books) => launch(books)} />);
    const tree = await render(page(true));
    const banner = await screen.findByTestId("library-review-banner");
    expect(screen.getByLabelText("Review 1 due")).toBeTruthy();
    await fireEvent.press(banner);
    expect(launch.mock.calls[0]?.[0].find((book) => book.fingerprint === "fp-guide")?.noteCount).toBe(1);
    await tree.rerender(page(true));
    for (const key of [shelfKey("fp-long"), shelfKey("fp-guide"), "reader.progress.fp-guide", "reader.learning.v1"]) {
      expect(get.mock.calls.filter(([id]) => id === key)).toHaveLength(1);
    }
    await tree.rerender(page(false));
    mockStore.delete("reader.learning.v1");
    await tree.rerender(page(true));
    await waitFor(() => expect(screen.queryByTestId("library-review-banner")).toBeNull());
  });

  it("puts the book being read first, with the line the reader stopped at", async () => {
    mockCached.add("cd".repeat(32));
    mockStore.set("reader.progress.fp-guide", JSON.stringify({
      updatedAt: 5, progression: 0.42, section: "Falling", line: "The earth falls away as fast as the stone does.",
    }));
    const onOpenBook = jest.fn<(book: LibraryBook) => void>();
    await render(wrap(<LibraryScreen onOpenBook={onOpenBook} />));
    const resume = await screen.findByLabelText("Continue A Field Guide to Gravity");
    expect(screen.getByTestId("library-last-line")).toHaveTextContent("The earth falls away as fast as the stone does.");
    expect(screen.getByText("Falling · 42%")).toBeTruthy();
    // It is not on the shelf a second time.
    expect(screen.getAllByTestId("library-guide")).toHaveLength(1);
    await fireEvent.press(resume);
    expect(onOpenBook.mock.calls[0]![0].fingerprint).toBe("fp-guide");
  });

  it("goes on from the line read last on the Mac", async () => {
    mockCached.add("cd".repeat(32));
    mockStore.set("reader.progress.fp-guide", JSON.stringify({ updatedAt: 5, progression: 0.42, line: "The earth falls away." }));
    mockSyncState.current = {
      status: unpairedStatus, isPaired: true, books: [], uploads: {}, conflicts: [], pairingError: null,
      mergeShelf: (shelf) => shelf, recordsFor: () => [], importBook: jest.fn<(prepared: { sha256: string }) => Promise<{ bookId: string; existing: boolean }>>(),
      readElsewhere: (id) => (id === "fp-guide"
        ? { device: "your Mac", at: 9, locator: { format: "markdown", anchor: "mdloc(s=1,a=light)" }, line: "Light falls evenly.", section: "Light" } : null),
    };
    await render(wrap(<LibraryScreen onOpenBook={() => undefined} />));
    const resume = await screen.findByLabelText("Continue A Field Guide to Gravity");
    expect(screen.getByTestId("library-last-line")).toHaveTextContent("Light falls evenly.");
    expect(screen.getByTestId("library-last-place")).toHaveTextContent("Light · last read on your Mac");
    expect(resume.props.accessibilityHint).toContain("Light falls evenly. Last read on your Mac.");
    mockSyncState.current = null;
  });

  it("keeps everyday sync at the end of the shelf and brings a problem to the top", async () => {
    await render(wrap(<LibraryScreen onOpenBook={() => undefined} />));
    await fireEvent.press(await screen.findByLabelText("sync unpaired"));
    expect(screen.getByText("Connect to your Mac")).toBeTruthy();
    await fireEvent.press(screen.getByLabelText("Close sync sheet"));
    expect(screen.queryByTestId("sync-sheet")).toBeNull();
    expect(screen.getAllByTestId("sync-status-chip")).toHaveLength(1);
  });

  it("reads the shelf again when it comes back on screen, and leaves it alone meanwhile", async () => {
    mockCached.add("cd".repeat(32));
    const page = (active: boolean) => wrap(<LibraryScreen active={active} onOpenBook={() => undefined} />);
    const shown = await render(page(true));
    await waitFor(() => expect(screen.getByTestId("library-guide")).toBeTruthy());
    await shown.rerender(page(false));
    mockStore.set("reader.progress.fp-guide", JSON.stringify({ updatedAt: 5, progression: 0.42 }));
    expect(screen.queryByLabelText("Continue A Field Guide to Gravity")).toBeNull();
    await shown.rerender(page(true));
    expect(await screen.findByLabelText("Continue A Field Guide to Gravity")).toBeTruthy();
  });
});

describe("incoming Open-With files", () => {
  afterEach(() => {
    mockSyncState.current = null;
    mockReadIncomingBytes.mockReset();
    mockWriteAddedBook.mockClear();
    mockDiscardIncomingCopy.mockClear();
  });

  function makeSync(existing: boolean) {
    return {
      status: unpairedStatus,
      isPaired: false,
      books: [],
      uploads: {},
      conflicts: [],
      pairingError: null,
      mergeShelf: (shelf: unknown) => shelf,
      recordsFor: () => [],
      importBook: jest.fn(async (prepared: { sha256: string }) => ({
        bookId: `sha256:${prepared.sha256}`,
        existing,
      })),
    };
  }

  it("imports and immediately opens an incoming Markdown file", async () => {
    const sync = makeSync(false);
    mockSyncState.current = sync;
    const mdBytes = new TextEncoder().encode("# Bad Philosophy\n\nPopper and Kuhn.\n");
    mockReadIncomingBytes.mockResolvedValue(mdBytes);

    const onOpenBook = jest.fn();
    const onIncomingHandled = jest.fn();
    const uri = "file:///data/user/0/com.reader/cache/Inbox/12-a-physicists-history-of-bad-philosophy.md";

    await render(
      wrap(
        <LibraryScreen
          incoming={{ uri }}
          onIncomingHandled={onIncomingHandled}
          onOpenBook={onOpenBook}
        />,
      ),
    );

    await waitFor(() => expect(onOpenBook).toHaveBeenCalledTimes(1));
    expect(onIncomingHandled).toHaveBeenCalledTimes(1);
    expect(mockWriteAddedBook).toHaveBeenCalledTimes(1);
    expect(mockDiscardIncomingCopy).toHaveBeenCalledWith(uri);
    expect(onOpenBook.mock.calls[0]![0]).toMatchObject({
      format: "markdown",
      title: "12-a-physicists-history-of-bad-philosophy",
      filename: "12-a-physicists-history-of-bad-philosophy.md",
      cached: true,
    });
  });

  it("immediately opens an incoming file even when it is already in the library", async () => {
    const sync = makeSync(true);
    mockSyncState.current = sync;
    const mdBytes = new TextEncoder().encode("# Already Imported\n");
    mockReadIncomingBytes.mockResolvedValue(mdBytes);

    const onOpenBook = jest.fn();
    const uri = "file:///data/user/0/com.reader/cache/Inbox/already-there.md";

    await render(wrap(<LibraryScreen incoming={{ uri }} onOpenBook={onOpenBook} />));

    await waitFor(() => expect(onOpenBook).toHaveBeenCalledTimes(1));
    expect(onOpenBook.mock.calls[0]![0]).toMatchObject({
      format: "markdown",
      title: "already-there",
      cached: true,
    });
  });

  it("still shows 'Already in your library' when picking an existing file via the + button", async () => {
    const sync = makeSync(true);
    mockSyncState.current = sync;
    const mdBytes = new TextEncoder().encode("# Picked Duplicate\n");
    mockReadIncomingBytes.mockResolvedValue(mdBytes);
    (DocumentPicker.getDocumentAsync as jest.Mock<typeof DocumentPicker.getDocumentAsync>).mockResolvedValueOnce({
      canceled: false,
      assets: [{ uri: "file:///cache/DocumentPicker/picked.md", name: "picked.md", lastModified: 0 }],
    });

    const onOpenBook = jest.fn();
    await render(wrap(<LibraryScreen onOpenBook={onOpenBook} />));
    const button = await screen.findByRole("button", { name: "Add book" });
    await fireEvent.press(button);

    await waitFor(() => expect(screen.getByTestId("library-notice")).toBeTruthy());
    expect(screen.getByText("Already in your library")).toBeTruthy();
    expect(onOpenBook).not.toHaveBeenCalled();
  });
});
