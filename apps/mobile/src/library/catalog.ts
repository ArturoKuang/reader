import type { BookFileFormat } from "../contract/bookIdentity";
import { progressRatio, type BookProgress } from "./progress";
import type { BookUploadState, ReadElsewhere } from "../sync/engine";
import type { BookListItem, KnownBookFormat } from "../sync/wire";

export type LibrarySource = "sample" | "local" | "synced" | "both";

export interface SampleBookSpec {
  title: string;
  format: KnownBookFormat;
  fingerprint: string;
  sha256: string;
  size: number;
  docId?: string;
  filename: string;
  testID: string;
}

export interface LibraryBook {
  id: string;
  title: string;
  format: BookFileFormat;
  fingerprint: string;
  sha256: string;
  size: number;
  docId?: string;
  filename: string;
  source: LibrarySource;
  cached: boolean;
  waitingForSpace: boolean;
  highlightCount: number;
  noteCount: number;
  progress: number | null;
  page?: number;
  pageCount?: number;
  lastReadAt: number;
  /** The sentence and the chapter the reader left off at. */
  line?: string;
  section?: string;
  /** The device it was last read on, when that was not this one: "your Mac". */
  readOn?: string;
  /** A picture of the cover, once the book has been opened here. */
  cover?: string;
  /** Added on this phone and not on the Mac mini yet. */
  upload?: BookUploadState | null;
  /** Listed by the Mac mini, but its file has not finished uploading from another device (spec §5.7). */
  notReady?: boolean;
  testID?: string;
}

export interface LibraryCounts {
  highlights: number;
  notes: number;
}

export interface BuildLibraryInput {
  samples: readonly SampleBookSpec[];
  remote: readonly BookListItem[];
  pausedBookIds: readonly string[];
  counts: Readonly<Record<string, LibraryCounts>>;
  progress: Readonly<Record<string, BookProgress | null | undefined>>;
  elsewhere?: Readonly<Record<string, ReadElsewhere | null>>;
  cachedSha: ReadonlySet<string>;
  uploads?: Readonly<Record<string, BookUploadState>>;
  coverOf?: (sha256: string) => string | undefined;
}

/** Parses formats this phone can render; returns null for unknown future formats instead of misclassifying as PDF. */
export function parseBookFormat(value: string): BookFileFormat | null {
  const normalized = value.trim().toLowerCase();
  if (normalized === "pdf") return "pdf";
  if (normalized === "epub") return "epub";
  if (normalized === "html" || normalized === "htm") return "html";
  if (normalized === "markdown" || normalized === "md") return "markdown";
  return null;
}

export function bookFormatLabel(format: BookFileFormat): string {
  if (format === "markdown") return "MD";
  return format.toUpperCase();
}

function shaOf(fingerprintOrSha: string): string {
  return fingerprintOrSha.startsWith("sha256:") ? fingerprintOrSha.slice("sha256:".length) : fingerprintOrSha;
}

function bookIdOf(sha256: string): string {
  return sha256.startsWith("sha256:") ? sha256 : `sha256:${sha256}`;
}

function countsFor(map: BuildLibraryInput["counts"], bookId: string): LibraryCounts {
  return map[bookId] ?? map[shaOf(bookId)] ?? { highlights: 0, notes: 0 };
}

/** Where the reader left off, on whichever device they read last. */
function placeIn(input: BuildLibraryInput, bookId: string) {
  const here = input.progress[bookId] ?? input.progress[shaOf(bookId)] ?? null;
  const there = input.elsewhere?.[bookId];
  if (there && there.at > (here?.updatedAt ?? 0)) {
    return {
      progress: there.fraction ?? null, page: there.locator.format === "pdf" ? there.locator.page : undefined, pageCount: undefined,
      lastReadAt: there.at, line: there.line, section: there.section, readOn: there.device,
    };
  }
  return {
    progress: progressRatio(here), page: here?.page, pageCount: here?.pageCount,
    lastReadAt: here?.updatedAt ?? 0, line: here?.line, section: here?.section,
  };
}

function fromSample(
  sample: SampleBookSpec,
  input: BuildLibraryInput,
  remote?: BookListItem,
): LibraryBook {
  const id = sample.fingerprint;
  const counts = countsFor(input.counts, id);
  const paused = input.pausedBookIds.includes(id) || input.pausedBookIds.includes(sample.sha256);
  return {
    id,
    title: remote?.title || sample.title,
    format: sample.format,
    fingerprint: sample.fingerprint,
    sha256: sample.sha256,
    size: remote?.size || sample.size,
    docId: remote?.docId ?? sample.docId,
    filename: remote?.filename || sample.filename,
    source: remote ? "both" : "sample",
    cached: true,
    waitingForSpace: paused,
    highlightCount: counts.highlights,
    noteCount: counts.notes,
    ...placeIn(input, id),
    cover: input.coverOf?.(sample.sha256),
    upload: null,
    testID: sample.testID,
  };
}

function fromRemote(item: BookListItem, input: BuildLibraryInput): LibraryBook | null {
  const format = parseBookFormat(item.format);
  if (!format) return null;
  const id = item.bookId;
  const sha = shaOf(item.sha256 || id);
  const counts = countsFor(input.counts, id);
  const paused = input.pausedBookIds.includes(id) || input.pausedBookIds.includes(bookIdOf(sha));
  return {
    id,
    title: item.title || item.filename || "Untitled",
    format,
    fingerprint: format === "html" ? id : bookIdOf(sha),
    sha256: sha,
    size: item.size,
    docId: item.docId,
    filename: item.filename,
    source: format === "html" ? "local" : "synced",
    cached: input.cachedSha.has(sha),
    waitingForSpace: paused,
    highlightCount: counts.highlights,
    noteCount: counts.notes,
    ...placeIn(input, id),
    cover: input.coverOf?.(sha),
    upload: input.uploads?.[id] ?? null,
    // The list this phone kept from last time does not say which files the Mac has.
    notReady: format !== "html" && item.version > 0 && !item.hasBlob && !item.files.some((file) => file.hasBlob),
  };
}

/**
 * Sample books always appear (and keep their Maestro testIDs). Synced books
 * that share a sample SHA are merged, not duplicated. Books still uploading
 * from this phone come first, then most recently read.
 */
export function buildLibrary(input: BuildLibraryInput): LibraryBook[] {
  const used = new Set<string>();
  const books: LibraryBook[] = [];
  for (const sample of input.samples) {
    const remote = input.remote.find((item) => {
      const sha = shaOf(item.sha256 || item.bookId);
      return sha === sample.sha256 || item.bookId === sample.fingerprint;
    });
    if (remote) {
      used.add(remote.bookId);
      used.add(shaOf(remote.sha256 || remote.bookId));
    }
    books.push(fromSample(sample, input, remote));
  }
  for (const item of input.remote) {
    const sha = shaOf(item.sha256 || item.bookId);
    if (used.has(item.bookId) || used.has(sha)) continue;
    const mapped = fromRemote(item, input);
    if (mapped) books.push(mapped);
  }
  return books.sort((left, right) => {
    const leftUpload = left.upload ? 1 : 0;
    const rightUpload = right.upload ? 1 : 0;
    if (leftUpload !== rightUpload) return rightUpload - leftUpload;
    if (right.lastReadAt !== left.lastReadAt) return right.lastReadAt - left.lastReadAt;
    const leftSample = left.source === "synced" ? 1 : 0;
    const rightSample = right.source === "synced" ? 1 : 0;
    if (leftSample !== rightSample) return leftSample - rightSample;
    return left.title.localeCompare(right.title);
  });
}

export function librarySubtitle(book: LibraryBook): string {
  const format = bookFormatLabel(book.format);
  if (book.upload === "paused") return `${format} · On this phone only · Mac mini is full`;
  if (book.upload === "queued") return `${format} · On this phone · uploads when you're connected`;
  if (book.upload === "uploading") return `${format} · Adding to Mac mini…`;
  if (book.upload === "failed") return `${format} · Upload failed`;
  if (book.waitingForSpace) return `${format} · Waiting for space`;
  const counts: string[] = [];
  // A book still marked Continue reading should never appear finished.
  if (book.progress !== null) counts.push(`${book.progress === 1 ? 100 : Math.min(99, Math.round(book.progress * 100))}%`);
  else if (book.page) counts.push(`p. ${book.page}`);
  counts.push(`${book.highlightCount} highlight${book.highlightCount === 1 ? "" : "s"}`);
  if (book.noteCount > 0) counts.push(`${book.noteCount} note${book.noteCount === 1 ? "" : "s"}`);
  counts.push(format);
  if (book.source === "local") return book.cached ? counts.concat("On this phone only").join(" · ") : "Add this file again to read it";
  if (book.source !== "sample" && !book.cached && book.notReady) return `On Mac mini · ${format} · Not ready yet`;
  if (book.source !== "sample" && !book.cached) {
    const size = book.size > 0 ? ` · ${formatSize(book.size)}` : "";
    return `On Mac mini · ${format}${size} · Tap to download`;
  }
  return counts.join(" · ");
}

/** The few words under a cover. */
export function shelfCaption(book: LibraryBook): string {
  if (book.upload === "paused" || book.waitingForSpace) return "Waiting for space";
  if (book.upload === "queued") return "Only on this phone";
  if (book.upload === "uploading") return "Adding to your Mac…";
  if (book.upload === "failed") return "Upload failed";
  if (book.source === "local" && !book.cached) return "Add it again to read";
  if (!book.cached) return book.notReady ? "Not ready yet" : "On your Mac";
  if (book.progress) return book.progress === 1 ? "Finished" : percentRead(book.progress);
  return { pdf: "PDF", epub: "EPUB", markdown: "Markdown", html: "Web page" }[book.format];
}

/** Never 0% once begun, nor 100% before the end. */
export function percentRead(progress: number): string {
  return `${Math.min(99, Math.max(1, Math.round(progress * 100)))}%`;
}

/** "Struggle for existence · 14% · last read on your Mac". */
export function lastPlace({ section, page, progress, readOn }: LibraryBook): string {
  const place = [section ?? (page ? `Page ${page}` : undefined), progress ? percentRead(progress) : undefined].filter(Boolean).join(" · ");
  if (!readOn) return place;
  return place ? `${place} · last read on ${readOn}` : `Last read on ${readOn}`;
}

/** The remembered line, cut at a word when it is long. */
export function lastLine({ line }: LibraryBook, limit = 110): string | undefined {
  if (!line || line.length <= limit) return line;
  return `${line.slice(0, limit).replace(/\s+\S*$/, "")}…`;
}

export function formatSize(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.round(bytes / 1024)} KB`;
  const mb = bytes / (1024 * 1024);
  return `${mb >= 10 ? Math.round(mb) : mb.toFixed(1)} MB`;
}
