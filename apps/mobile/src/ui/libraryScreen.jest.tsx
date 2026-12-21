import { afterEach, describe, expect, it, jest } from "@jest/globals";
import type { ReactElement } from "react";
import { fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import * as DocumentPicker from "expo-document-picker";
import { SafeAreaProvider } from "react-native-safe-area-context";
import { unpairedStatus } from "../sync/controller";
import { LibraryScreen } from "./LibraryScreen";

const longTitle =
  "A very long book title that should wrap onto two lines and then ellipsize at the tail when it keeps going";

jest.mock("@react-native-async-storage/async-storage", () => ({
  __esModule: true,
  default: {
    getItem: jest.fn(async () => null),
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
  cachedShaSet: () => new Set(),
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
    expect(screen.getByTestId("library-add-book")).toHaveStyle({ minHeight: 44, minWidth: 44 });
  });
});

describe("library search field", () => {
  it("filters the shelf while keeping search scoped to the whole library", async () => {
    const onOpenSearch = jest.fn();
    await render(wrap(<LibraryScreen onOpenBook={() => undefined} onOpenSearch={onOpenSearch} />));
    await waitFor(() => expect(screen.getByTestId("library-long-title")).toBeTruthy());
    const markdown = screen.getByRole("button", { name: "Markdown" });
    await fireEvent.press(markdown);
    expect(markdown.props.accessibilityState.selected).toBe(true);
    expect(screen.getByTestId("library-guide")).toBeTruthy();
    expect(screen.queryByTestId("library-long-title")).toBeNull();
    expect(screen.getByText("Search highlights, notes and words")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("library-search"));
    expect(onOpenSearch).toHaveBeenCalledTimes(1);
    expect((onOpenSearch.mock.calls[0]![0] as { id: string }[]).map((book) => book.id).sort()).toEqual(["fp-guide", "fp-long"]);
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
