import { docIdForBook, isHtmlFilename, isMarkdownFilename, sniffBookFormat, type BookFileFormat } from "../contract/bookIdentity";
import { sha256Hex } from "../sync/blobs";
import type { RegisterBookRequest } from "../sync/wire";

/** A book handed to Reader: picked, shared, or opened from Files. */
export interface IncomingBook {
  uri: string;
  name?: string | null;
}

export interface PreparedBook extends RegisterBookRequest {
  format: BookFileFormat;
  bytes: Uint8Array;
}

export class NotABookError extends Error {
  constructor() {
    super("Reader opens PDF, EPUB, Markdown, and HTML files");
  }
}

function lastPathPart(uri: string): string {
  const clean = uri.split(/[?#]/)[0];
  const part = clean.slice(clean.lastIndexOf("/") + 1);
  try {
    return decodeURIComponent(part);
  } catch {
    return part;
  }
}

/** A filename with the right extension. Content URIs often carry an opaque id instead of a name. */
export function bookFilename(name: string | null | undefined, uri: string, format: BookFileFormat): string {
  const raw = (name ?? "").trim() || lastPathPart(uri).trim();
  const base = raw.replace(/[/\\]/g, "_");
  const ext = format === "markdown" ? ".md" : `.${format}`;
  if (base.length === 0) return `Untitled${ext}`;
  if (format === "html" && isHtmlFilename(base)) return base;
  if (format === "markdown" && isMarkdownFilename(base)) return base;
  return base.toLowerCase().endsWith(ext) ? base : `${base}${ext}`;
}

/** Title the way Reader on the Mac sets it: the filename without its extension. */
export function bookTitle(filename: string): string {
  const dot = filename.lastIndexOf(".");
  return dot > 0 ? filename.slice(0, dot) : filename;
}

/**
 * Everything the sync register needs, from the file's bytes: SHA-256, size,
 * format, and the same `docId` Reader on the Mac would send (SYNC_SPEC §3.3).
 */
export async function prepareBook(bytes: Uint8Array, incoming: IncomingBook): Promise<PreparedBook> {
  const format = sniffBookFormat(bytes, incoming.name ?? lastPathPart(incoming.uri));
  if (!format) throw new NotABookError();
  const filename = bookFilename(incoming.name, incoming.uri, format);
  const docId = docIdForBook(format, bytes);
  return {
    sha256: await sha256Hex(bytes),
    size: bytes.byteLength,
    format,
    ...(docId ? { docId } : {}),
    title: bookTitle(filename),
    filename,
    bytes,
  };
}

/** True for URLs that carry a book file rather than a readersync:// link. */
export function isBookFileUrl(url: string): boolean {
  return url.startsWith("content://") || url.startsWith("file://");
}
