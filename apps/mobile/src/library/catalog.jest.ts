import { describe, expect, it } from "@jest/globals";
import { buildLibrary, formatSize, lastPlace, librarySubtitle, parseBookFormat } from "./catalog";
import type { BookListItem } from "../sync/wire";

const PDF = "f4e07738d0e88e10d71d2ea7cadf2ffdca9165c02b117a35fc60bcd4b76ec055";
const OTHER = "ab".repeat(32);

const samples = [
  {
    title: "Moby-Dick, opening",
    format: "pdf" as const,
    fingerprint: `sha256:${PDF}`,
    sha256: PDF,
    size: 1397,
    filename: "ishmael-pdf.pdf",
    testID: "library-pdf",
  },
  {
    title: "Moby-Dick, opening",
    format: "epub" as const,
    fingerprint: "sha256:" + "cd".repeat(32),
    sha256: "cd".repeat(32),
    size: 2284,
    filename: "ishmael-epub.epub",
    testID: "library-epub",
  },
];

function remote(partial: Partial<BookListItem> & Pick<BookListItem, "bookId" | "sha256">): BookListItem {
  return {
    title: "Book C",
    filename: "c.pdf",
    format: "pdf",
    size: 48 * 1024 * 1024,
    hasBlob: true,
    files: [],
    version: 1,
    seq: 1,
    ...partial,
  };
}

describe("buildLibrary", () => {
  it("keeps sample testIDs and merges a synced copy of the same SHA", () => {
    const books = buildLibrary({
      samples,
      remote: [remote({ bookId: `sha256:${PDF}`, sha256: PDF, title: "Moby-Dick, opening", size: 1397 })],
      pausedBookIds: [],
      counts: { [`sha256:${PDF}`]: { highlights: 2, notes: 1 } },
      progress: { [`sha256:${PDF}`]: { page: 1, pageCount: 2, updatedAt: 50 } },
      cachedSha: new Set(),
    });
    expect(books).toHaveLength(2);
    expect(books[0]?.testID).toBe("library-pdf");
    expect(books[0]?.source).toBe("both");
    expect(books[0]?.cached).toBe(true);
    expect(books[0]?.highlightCount).toBe(2);
    expect(books[0]?.noteCount).toBe(1);
    expect(books[0]?.progress).toBe(0.5);
    expect(librarySubtitle({ ...books[0]!, progress: 0.997 })).toMatch(/^99%/);
    expect(librarySubtitle({ ...books[0]!, progress: 1 })).toMatch(/^100%/);
    expect(librarySubtitle(books[0]!)).toBe("50% · 2 highlights · 1 note · PDF");
  });

  it("shows the place on the device read last", () => {
    const place = (at: number) => ({ device: "your Mac", at, locator: { format: "pdf" as const, page: 40 }, line: "Two canine animals.", section: "Chapter 3", fraction: 0.4 });
    const shelf = (at: number) => buildLibrary({
      samples, remote: [], pausedBookIds: [], counts: {}, cachedSha: new Set(),
      progress: { [`sha256:${PDF}`]: { page: 1, pageCount: 2, line: "Call me Ishmael.", updatedAt: 50 } },
      elsewhere: { [`sha256:${PDF}`]: place(at), [samples[1]!.fingerprint]: null },
    })[0]!;
    expect(shelf(60)).toMatchObject({ testID: "library-pdf", readOn: "your Mac", line: "Two canine animals.", section: "Chapter 3", progress: 0.4, page: 40, lastReadAt: 60 });
    expect(lastPlace(shelf(60))).toBe("Chapter 3 · 40% · last read on your Mac");
    expect(lastPlace({ ...shelf(60), section: undefined, page: undefined, progress: null })).toBe("Last read on your Mac");
    expect(shelf(40)).toMatchObject({ line: "Call me Ishmael.", progress: 0.5, lastReadAt: 50 });
    expect(shelf(40).readOn).toBeUndefined();
    expect(lastPlace(shelf(40))).toBe("Page 1 · 50%");
  });

  it("sorts by most recently read and badges storage-full plus on-demand download", () => {
    const books = buildLibrary({
      samples,
      remote: [
        remote({ bookId: `sha256:${OTHER}`, sha256: OTHER, title: "Book C", size: 48 * 1024 * 1024, hasBlob: true }),
      ],
      pausedBookIds: [`sha256:${OTHER}`],
      counts: {},
      progress: { [`sha256:${OTHER}`]: { page: 12, pageCount: 100, updatedAt: 200 } },
      cachedSha: new Set(),
    });
    expect(books[0]?.id).toBe(`sha256:${OTHER}`);
    expect(books[0]?.waitingForSpace).toBe(true);
    expect(books[0]?.cached).toBe(false);
    expect(librarySubtitle(books[0]!)).toBe("PDF · Waiting for space");
    const downloaded = { ...books[0]!, waitingForSpace: false };
    expect(librarySubtitle(downloaded)).toBe("On Mac mini · PDF · 48 MB · Tap to download");
  });

  it("labels HTML as local and uses the same key for its progress and highlights", () => {
    const id = "local:html:" + OTHER;
    const [article] = buildLibrary({
      samples: [],
      remote: [remote({ bookId: id, format: "html", sha256: OTHER, filename: "Harbor.htm", hasBlob: false })],
      pausedBookIds: [],
      counts: { [id]: { highlights: 1, notes: 0 } },
      progress: { [id]: { progression: 0.4, updatedAt: 50 } },
      cachedSha: new Set([OTHER]),
    });
    expect(article).toMatchObject({ source: "local", format: "html", fingerprint: id, notReady: false });
    expect(librarySubtitle(article)).toBe("40% · 1 highlight · HTML · On this phone only");
  });

  it("supports markdown and ignores unsupported future remote formats instead of misclassifying them as pdf", () => {
    expect(parseBookFormat("PDF")).toBe("pdf");
    expect(parseBookFormat("epub")).toBe("epub");
    expect(parseBookFormat("markdown")).toBe("markdown");
    expect(parseBookFormat("md")).toBe("markdown");
    expect(parseBookFormat("djvu")).toBeNull();
    const mdSha = "ef".repeat(32);
    const books = buildLibrary({
      samples,
      remote: [
        remote({
          bookId: `sha256:${mdSha}`,
          sha256: mdSha,
          title: "Field Notes",
          filename: "note.md",
          format: "markdown",
          size: 2048,
        }),
        remote({
          bookId: `sha256:${OTHER}`,
          sha256: OTHER,
          title: "Future Scan",
          filename: "scan.djvu",
          format: "djvu",
        }),
      ],
      pausedBookIds: [],
      counts: {},
      progress: {},
      cachedSha: new Set([mdSha]),
    });
    const mdBook = books.find((book) => book.id === `sha256:${mdSha}`);
    expect(mdBook?.format).toBe("markdown");
    expect(librarySubtitle(mdBook!)).toBe("0 highlights · MD");
    expect(books.map((book) => book.id)).not.toContain(`sha256:${OTHER}`);
  });
});

describe("formatSize", () => {
  it("uses MB for large files", () => {
    expect(formatSize(48 * 1024 * 1024)).toBe("48 MB");
    expect(formatSize(1536)).toBe("2 KB");
  });
});

describe("books added on this phone", () => {
  it("lists uploading books first and says where the file is", () => {
    const added = remote({ bookId: `sha256:${OTHER}`, sha256: OTHER, title: "Added here", size: 10 });
    const base = { samples, pausedBookIds: [], counts: {}, progress: {}, cachedSha: new Set([OTHER]) };
    const queued = buildLibrary({ ...base, remote: [added], uploads: { [added.bookId]: "queued" } });
    expect(queued[0]?.title).toBe("Added here");
    expect(librarySubtitle(queued[0]!)).toBe("PDF · On this phone · uploads when you're connected");
    const failed = buildLibrary({ ...base, remote: [added], uploads: { [added.bookId]: "failed" } });
    expect(librarySubtitle(failed[0]!)).toBe("PDF · Upload failed");
    const done = buildLibrary({ ...base, remote: [added] });
    expect(done.find((book) => book.id === added.bookId)?.upload).toBeNull();
    const full = buildLibrary({ ...base, remote: [added], uploads: { [added.bookId]: "paused" } });
    expect(librarySubtitle(full[0]!)).toBe("PDF · On this phone only · Mac mini is full");
  });

  it("says a book from another device is not ready while its file is still uploading", () => {
    const pending = remote({ bookId: `sha256:${OTHER}`, sha256: OTHER, title: "From the Mac", size: 10, hasBlob: false });
    const base = { samples, pausedBookIds: [], counts: {}, progress: {}, cachedSha: new Set<string>() };
    const row = buildLibrary({ ...base, remote: [pending] }).find((book) => book.id === pending.bookId)!;
    expect(row.notReady).toBe(true);
    expect(librarySubtitle(row)).toBe("On Mac mini · PDF · Not ready yet");
  });
});
