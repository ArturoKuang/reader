import { describe, expect, it, jest } from "@jest/globals";
import type { ReactElement } from "react";
import { fireEvent, render, screen, waitFor } from "@testing-library/react-native";
import { SafeAreaProvider } from "react-native-safe-area-context";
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

jest.mock("../sync/SyncProvider", () => ({
  useSync: () => null,
}));

jest.mock("../reader/bookCache", () => ({
  cachedShaSet: () => new Set(),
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
  it("opens search with the books on screen", async () => {
    const onOpenSearch = jest.fn();
    await render(wrap(<LibraryScreen onOpenBook={() => undefined} onOpenSearch={onOpenSearch} />));
    await waitFor(() => expect(screen.getByTestId("library-long-title")).toBeTruthy());
    expect(screen.getByText("Search highlights, notes and words")).toBeTruthy();
    await fireEvent.press(screen.getByTestId("library-search"));
    expect(onOpenSearch).toHaveBeenCalledTimes(1);
    expect((onOpenSearch.mock.calls[0]![0] as { id: string }[]).map((book) => book.id)).toHaveLength(1);
  });
});
