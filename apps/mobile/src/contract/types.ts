/**
 * Core record and anchor types for the phone app.
 * Shared tokens and sync schema wire primitives are generated from
 * `spec/tokens.json` (`Scripts/gen-tokens.py`) and
 * `docs/sync-design/tools/make_schemas.py` (`Scripts/gen-contract.py`).
 *
 * A book is `fingerprint` (`sha256:` + lowercase hex of the file bytes)
 * plus its PDF id or EPUB id. A highlight and its note are separate
 * records keyed by book, kind, and id. The note reuses the highlight id.
 * The highlight record does not carry a note id.
 */

import type {
  EpubLocator,
  JsonValue,
  Locator,
  MarkdownLocator,
  PassageAnchor,
  PdfLocator,
  PdfPoint,
} from "./schema.generated";
import { SHARED_HIGHLIGHT_HEX, SHARED_HIGHLIGHT_OPACITY } from "./tokens.generated";

export type {
  EpubLocator,
  JsonValue,
  Locator,
  MarkdownLocator,
  PassageAnchor,
  PdfLocator,
  PdfPoint,
};

/**
 * Generated from `spec/tokens.json` (`HighlightPalette.hex`). Files store the
 * 1-based index, so order is the contract.
 */
export const HIGHLIGHT_PALETTE = SHARED_HIGHLIGHT_HEX;

export const HIGHLIGHT_OPACITY = SHARED_HIGHLIGHT_OPACITY;

export type HighlightColor = 1 | 2 | 3 | 4 | 5 | 6;

export function isHighlightColor(color: number): color is HighlightColor {
  return Number.isInteger(color) && color >= 1 && color <= HIGHLIGHT_PALETTE.length;
}

export function clampHighlightColor(color: number): HighlightColor {
  return isHighlightColor(color) ? color : 1;
}

/** Content-addressed book fingerprint (`sha256:` + 64 lowercase hex digits). */
export type Fingerprint = `sha256:${string}`;

export function isFingerprint(value: string): value is Fingerprint {
  return /^sha256:[0-9a-f]{64}$/.test(value);
}

/**
 * Identity of one book file. Equal fingerprints are the same bytes.
 * A non-empty pdfId or epubId still matches after a small edit that
 * changes the digest (SidecarStore identity match).
 */
export interface BookIdentity {
  /** `sha256:` + 64 lowercase hex digits. Never the bare digest. */
  fingerprint: string;
  /** PDF trailer `/ID`, lowercase hex digits only. Absent for EPUB and when missing. */
  pdfId?: string;
  /** First `dc:identifier`, trimmed. Absent for PDF and when missing. */
  epubId?: string;
}

export interface HighlightRecord extends PassageAnchor {
  /** Client-made `h_` + lowercase UUID without hyphens. */
  id: string;
  /** 1...6. */
  color: number;
  /**
   * PDF user space `[minX, minY, maxX, maxY]`, origin bottom-left.
   * Empty for EPUB and for this text spike.
   */
  rects: number[][];
  /** Optional linked note ID (Mac sidecar `note` key). */
  noteId?: string;
  /** Unknown comment keys, passed through untouched. */
  extras: { [key: string]: JsonValue };
}

export interface NoteRecord extends PassageAnchor {
  /** The same id as the highlight this note belongs to. */
  id: string;
  /** ISO-8601 when the app set it. */
  created?: string;
  /** ISO-8601 when the app set it. */
  updated?: string;
  /** Default false. The sidecar writes `ai` only when true. */
  ai: boolean;
  provider?: string;
  /** Default `passage`. The sidecar writes `scope` only when it differs. */
  scope: string;
  body: string;
  /** Optional back-reference to the linked highlight ID. */
  highlightId?: string;
  extras: { [key: string]: JsonValue };
}

export interface LookupRecord extends PassageAnchor {
  /** Client-made `l_` + lowercase UUID without hyphens. Sidecar key is `lookup`. */
  id: string;
  sentence: string;
  date: string;
  extras: { [key: string]: JsonValue };
}

export interface WordRecord {
  /**
   * `w_` + the normalized word. Deterministic across clients, not a UUID.
   * See `wordId`.
   */
  id: string;
  /** Normalized spelling, which is also the `##` heading. */
  word: string;
  definition: string;
  explanation?: string;
  explanationProvider?: string;
  pronunciation?: string;
  partOfSpeech?: string;
  learned: boolean;
  lookups: LookupRecord[];
  extras: { [key: string]: JsonValue };
}

export type IdentityMatch = "exact" | "stableID" | "different";

export type ReadingLocator = Locator;

export interface BookmarkRecord {
  id: string;
  label: string;
  page?: number;
  cfi?: string;
  section?: string;
  anchor?: string;
  scrollFraction?: number;
  created: string;
}

export interface MarkRecord {
  /** Single key: a-z / 0-9 for book-local marks, A-Z for global cross-book marks. */
  key: string;
  isGlobal: boolean;
  bookId: string;
  bookTitle?: string;
  label?: string;
  page?: number;
  cfi?: string;
  section?: string;
  anchor?: string;
  scrollFraction?: number;
  updated: string;
}

export interface TocItem {
  id: string;
  label: string;
  level: number;
  page?: number;
  href?: string;
  cfi?: string;
  anchorId?: string;
}
