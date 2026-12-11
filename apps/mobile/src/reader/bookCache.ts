import { Directory, File, Paths } from "expo-file-system";
import type { BookFileFormat } from "../contract/bookIdentity";

function booksRoot(): Directory {
  const root = new Directory(Paths.cache, "reader-books");
  if (!root.exists) root.create({ intermediates: true });
  return root;
}

/** Books added on this phone. Documents, not caches: the OS must not purge a book that is not uploaded yet. */
function addedRoot(): Directory {
  const root = new Directory(Paths.document, "reader-books");
  if (!root.exists) root.create({ intermediates: true });
  return root;
}

function bookExtension(format: BookFileFormat): string {
  if (format === "epub") return "epub";
  if (format === "markdown") return "md";
  return "pdf";
}

function bookName(sha256: string, format: BookFileFormat): string {
  return `${sha256}.${bookExtension(format)}`;
}

export function cachedBookFile(sha256: string, format: BookFileFormat): File {
  return new File(booksRoot(), bookName(sha256, format));
}

export function addedBookFile(sha256: string, format: BookFileFormat): File {
  return new File(addedRoot(), bookName(sha256, format));
}

/** The added copy first, then the download cache. */
function localBookFile(sha256: string, format: BookFileFormat): File | null {
  const added = addedBookFile(sha256, format);
  if (added.exists) return added;
  const cached = cachedBookFile(sha256, format);
  return cached.exists ? cached : null;
}

export function isBookCached(sha256: string, format: BookFileFormat): boolean {
  return localBookFile(sha256, format) !== null;
}

export async function readCachedBookBase64(sha256: string, format: BookFileFormat): Promise<string | null> {
  return localBookFile(sha256, format)?.base64() ?? null;
}

export async function readLocalBookBytes(sha256: string, format: BookFileFormat): Promise<Uint8Array | null> {
  return localBookFile(sha256, format)?.bytes() ?? null;
}

/** Keep a book added on this phone. Same hash, same file: a second add writes nothing. */
export async function writeAddedBook(sha256: string, format: BookFileFormat, bytes: Uint8Array): Promise<void> {
  const file = addedBookFile(sha256, format);
  if (file.exists && file.size === bytes.byteLength) return;
  if (file.exists) file.delete();
  file.create();
  await file.write(bytes);
}

export async function writeCachedBook(sha256: string, format: BookFileFormat, bytes: Uint8Array): Promise<File> {
  const file = cachedBookFile(sha256, format);
  if (file.exists) file.delete();
  file.create();
  await file.write(bytes);
  return file;
}

export function cachedShaSet(books: readonly { sha256: string; format: BookFileFormat }[]): Set<string> {
  const cached = new Set<string>();
  for (const book of books) {
    if (isBookCached(book.sha256, book.format)) cached.add(book.sha256);
  }
  return cached;
}

/** Bytes of a picked, shared, or opened file (`file://` or Android `content://`). */
export async function readIncomingBytes(uri: string): Promise<Uint8Array> {
  return new File(uri).bytes();
}

/** Drop the temporary copy a picker or iOS Open In left behind. Never touches the added store. */
export function discardIncomingCopy(uri: string): void {
  if (!uri.startsWith("file://")) return;
  if (!uri.includes("/Inbox/") && !uri.includes("/DocumentPicker/")) return;
  try {
    const file = new File(uri);
    if (file.exists) file.delete();
  } catch {
    // A leftover temp copy is harmless.
  }
}
