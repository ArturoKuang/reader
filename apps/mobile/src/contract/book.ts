import type { BookIdentity, IdentityMatch } from "./types";
import { xmlElementsAllIn, xmlElementsNamed, xmlTextValue } from "./epubXml";
import { trimSwiftWhitespace } from "./wordId";

const FINGERPRINT = /^sha256:[0-9a-f]{64}$/;

/** True when the value is `sha256:` plus 64 lowercase hex digits. */
export function isSha256Fingerprint(value: string): boolean {
  return FINGERPRINT.test(value);
}

/**
 * SidecarStore.matchIdentity. Equal fingerprints win. Otherwise a non-empty
 * shared pdfId or epubId is the same book after a small edit. Anything else
 * is a different file and must be reanchored by quote + prefix + suffix.
 */
export function matchBookIdentity(
  current: BookIdentity,
  other: BookIdentity,
): IdentityMatch {
  if (other.fingerprint.length > 0 && current.fingerprint === other.fingerprint) {
    return "exact";
  }
  if (current.pdfId && other.pdfId && current.pdfId === other.pdfId) {
    return "stableID";
  }
  if (current.epubId && other.epubId && current.epubId === other.epubId) {
    return "stableID";
  }
  return "different";
}

const PDF_TAIL_SCAN_BYTES = 65_536;
const SLASH = 0x2f;
const I = 0x49;
const D = 0x44;
const LT = 0x3c;
const GT = 0x3e;

function scanPdfSlice(data: Uint8Array): string | undefined {
  let idAt = -1;
  for (let index = data.length - 3; index >= 0; index -= 1) {
    if (data[index] === SLASH && data[index + 1] === I && data[index + 2] === D) {
      idAt = index;
      break;
    }
  }
  if (idAt < 0) return undefined;
  const open = data.indexOf(LT, idAt + 3);
  if (open < 0) return undefined;
  const close = data.indexOf(GT, open + 1);
  if (close < 0) return undefined;
  let hex = "";
  for (let index = open + 1; index < close; index += 1) {
    const byte = data[index];
    const isDigit = byte >= 0x30 && byte <= 0x39;
    const isUpper = byte >= 0x41 && byte <= 0x46;
    const isLower = byte >= 0x61 && byte <= 0x66;
    if (isDigit || isLower) hex += String.fromCharCode(byte);
    else if (isUpper) hex += String.fromCharCode(byte + 0x20);
  }
  return hex.length === 0 ? undefined : hex;
}

/**
 * PDFIdentity.scan: the `pdfID` Reader on the Mac sends as `docId`.
 * ISO-Latin-1 bytes, last `/ID`, first `<…>` after it, hex digits only,
 * lowercased. The last 64 KiB is scanned first, then the whole file.
 * Works on bytes: Latin-1 maps each byte to one character, so byte offsets
 * and character offsets agree.
 */
export function scanPdfId(data: Uint8Array): string | undefined {
  if (data.length > PDF_TAIL_SCAN_BYTES) {
    const found = scanPdfSlice(data.subarray(data.length - PDF_TAIL_SCAN_BYTES));
    if (found) return found;
  }
  return scanPdfSlice(data);
}

/**
 * EPUBBook.identifier from an OPF document: the `dc:identifier` named by
 * `<package unique-identifier=…>`, else the first one (else a bare
 * `identifier`), tag-stripped, decoded and trimmed. Empty means absent.
 */
export function readEpubIdentifier(opf: string): string | undefined {
  const metadata = xmlElementsNamed("metadata", opf)[0]?.inner ?? opf;
  const uniqueIdentifierId = xmlElementsAllIn(opf).find(
    (element) => element.name === "package" || element.name.endsWith(":package"),
  )?.attributes["unique-identifier"];
  let candidates = xmlElementsNamed("dc:identifier", metadata);
  if (candidates.length === 0) candidates = xmlElementsNamed("identifier", metadata);
  let value: string | null = null;
  if (uniqueIdentifierId) {
    const matched = candidates.find((element) => element.attributes.id === uniqueIdentifierId);
    if (matched) value = xmlTextValue(matched);
  }
  if (value === null) value = candidates.map(xmlTextValue).find((text) => text !== null) ?? "";
  const trimmed = trimSwiftWhitespace(value);
  return trimmed.length === 0 ? undefined : trimmed;
}
