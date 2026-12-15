// Generated from docs/sync-design/tools/make_schemas.py by Scripts/gen-contract.py. Do not edit by hand.

export type JsonValue =
  | null
  | boolean
  | number
  | string
  | JsonValue[]
  | { [key: string]: JsonValue };

export type JsonObject = { [key: string]: JsonValue };

export const RECORD_KINDS = ["book", "highlight", "note", "word", "lookup", "position"] as const;
export type RecordKind = (typeof RECORD_KINDS)[number];
export type ClientKind = Exclude<RecordKind, "book">;

export const KNOWN_BOOK_FORMATS = ["pdf", "epub", "markdown"] as const;
export type KnownBookFormat = (typeof KNOWN_BOOK_FORMATS)[number];

export interface ExtrasCarrier {
  extras: { [key: string]: JsonValue };
}

export interface PassageAnchor {
  quote: string;
  prefix: string;
  suffix: string;
  page?: number;
  cfi?: string;
  section?: string;
}

export interface PdfPoint {
  x: number;
  y: number;
}

export interface PdfLocator {
  format: "pdf";
  page: number;
  point?: PdfPoint;
}

export interface EpubLocator {
  format: "epub";
  cfi: string;
  progression?: number;
}

export interface MarkdownLocator {
  format: "markdown";
  anchor: string;
  progression?: number;
}

export type Locator = PdfLocator | EpubLocator | MarkdownLocator;

export interface HighlightPayload extends PassageAnchor, ExtrasCarrier {
  color: number;
  rects?: number[][];
  noteId?: string | null;
}

export interface NotePayload extends PassageAnchor, ExtrasCarrier {
  created?: string;
  updated?: string;
  ai: boolean;
  provider?: string;
  scope: string;
  body: string;
  highlightId?: string | null;
}

export interface WordPayload extends ExtrasCarrier {
  word: string;
  definition: string;
  explanation?: string;
  explanationProvider?: string;
  pronunciation?: string;
  partOfSpeech?: string;
  learned: boolean;
}

export interface LookupPayload extends PassageAnchor, ExtrasCarrier {
  wordId: string;
  sentence: string;
  date: string;
}

export interface BookFileWire {
  sha256: string;
  size: number;
  addedAt: string;
}

export interface BookPayload extends ExtrasCarrier {
  title: string;
  filename: string;
  format: string;
  docId?: string;
  files: BookFileWire[];
  currentSha256: string;
}

export interface PositionPayload extends ExtrasCarrier {
  bookId: string;
  deviceId: string;
  locator: Locator;
}

export const SCHEMA_FIELD_SPECS = {
  book: { required: ["currentSha256", "extras", "filename", "files", "format", "title"], allowed: ["currentSha256", "docId", "extras", "filename", "files", "format", "title"] },
  highlight: { required: ["color", "extras", "prefix", "quote", "suffix"], allowed: ["cfi", "color", "extras", "noteId", "page", "prefix", "quote", "rects", "section", "suffix"] },
  note: { required: ["ai", "body", "extras", "prefix", "quote", "scope", "suffix"], allowed: ["ai", "body", "cfi", "created", "extras", "highlightId", "page", "prefix", "provider", "quote", "scope", "section", "suffix", "updated"] },
  word: { required: ["definition", "extras", "learned", "word"], allowed: ["definition", "explanation", "explanationProvider", "extras", "learned", "partOfSpeech", "pronunciation", "word"] },
  lookup: { required: ["date", "extras", "prefix", "quote", "sentence", "suffix", "wordId"], allowed: ["cfi", "date", "extras", "page", "prefix", "quote", "section", "sentence", "suffix", "wordId"] },
  position: { required: ["bookId", "deviceId", "extras", "locator"], allowed: ["bookId", "deviceId", "extras", "locator"] },
} as const;
