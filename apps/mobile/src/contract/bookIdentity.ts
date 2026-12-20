import { strFromU8, unzipSync } from "fflate";
import { readEpubIdentifier, scanPdfId } from "./book";
import { xmlFirstAttribute } from "./epubXml";

export type BookFileFormat = "pdf" | "epub" | "markdown" | "html";

/** Strict UTF-8 check, so invalid bytes fail like Swift `String(data:encoding: .utf8)`. */
function isValidUtf8(bytes: Uint8Array): boolean {
  let index = 0;
  while (index < bytes.length) {
    const lead = bytes[index];
    let need = 0;
    let min = 0;
    if (lead < 0x80) {
      index += 1;
      continue;
    } else if (lead >= 0xc2 && lead <= 0xdf) {
      need = 1;
      min = 0x80;
    } else if (lead >= 0xe0 && lead <= 0xef) {
      need = 2;
      min = 0x800;
    } else if (lead >= 0xf0 && lead <= 0xf4) {
      need = 3;
      min = 0x10000;
    } else {
      return false;
    }
    if (index + need >= bytes.length) return false;
    let value = lead & (0x3f >> need);
    for (let step = 1; step <= need; step += 1) {
      const next = bytes[index + step];
      if ((next & 0xc0) !== 0x80) return false;
      value = (value << 6) | (next & 0x3f);
    }
    if (value < min || value > 0x10ffff || (value >= 0xd800 && value <= 0xdfff)) return false;
    index += need + 1;
  }
  return true;
}

function decodeUtf8(bytes: Uint8Array | undefined): string | null {
  if (!bytes || !isValidUtf8(bytes)) return null;
  return strFromU8(bytes);
}

/**
 * `try? EPUBBook(data:).identifier`: unzip every entry (a broken entry fails
 * the whole book, as on the Mac), read `META-INF/container.xml`, then the OPF.
 * Any failure means no id.
 */
export function epubIdFromBytes(bytes: Uint8Array): string | undefined {
  let files: Record<string, Uint8Array>;
  try {
    files = unzipSync(bytes);
  } catch {
    return undefined;
  }
  const container = decodeUtf8(files["META-INF/container.xml"]);
  if (container === null) return undefined;
  const opfPath = xmlFirstAttribute("full-path", container);
  if (opfPath === undefined) return undefined;
  const opf = decodeUtf8(files[opfPath]);
  if (opf === null) return undefined;
  return readEpubIdentifier(opf);
}

/**
 * The sync `docId` Reader on the Mac registers for this file:
 * `pdfID` for PDFs, `epubID` for EPUBs (SYNC_SPEC §1.1, §3.3). Undefined for
 * Markdown or when the file has none; the server then matches on SHA-256 only.
 */
export function docIdForBook(format: BookFileFormat, bytes: Uint8Array): string | undefined {
  if (format === "pdf") return scanPdfId(bytes);
  if (format === "epub") return epubIdFromBytes(bytes);
  return undefined;
}

export function isMarkdownFilename(name: string | undefined): boolean {
  const lower = (name ?? "").trim().toLowerCase();
  return lower.endsWith(".md") || lower.endsWith(".markdown") || lower.endsWith(".mdown");
}

export function isHtmlFilename(name: string): boolean {
  return /\.html?$/i.test(name.trim());
}

function hasNulByte(bytes: Uint8Array): boolean {
  return bytes.includes(0);
}

/** Recognize binary signatures first, then UTF-8 articles by filename. Anything else is not a book. */
export function sniffBookFormat(bytes: Uint8Array, name?: string): BookFileFormat | null {
  const head = String.fromCharCode(...bytes.subarray(0, 64));
  if (head.includes("%PDF-")) return "pdf";
  if (head.startsWith("PK\u0003\u0004") && head.includes("mimetypeapplication/epub+zip")) return "epub";
  const lower = (name ?? "").trim().toLowerCase();
  if (lower.endsWith(".pdf") && head.includes("%PDF")) return "pdf";
  if (lower.endsWith(".epub") && head.startsWith("PK")) return "epub";
  if (isHtmlFilename(lower) && bytes.length && !hasNulByte(bytes) && isValidUtf8(bytes)) return "html";
  if (isMarkdownFilename(lower) && !hasNulByte(bytes) && isValidUtf8(bytes)) return "markdown";
  return null;
}
