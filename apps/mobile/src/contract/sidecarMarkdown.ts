import {
  compareCodePoints,
  highlightSidecarObject,
  noteSidecarObject,
  parseReaderComment,
  readerComment,
} from "./sidecar";
import {
  blockquote,
  defaultFrontMatter,
  displayTitle,
  extractExtras,
  headingLocation,
  parseCommentObject,
  parseHeading,
  readBool,
  readInt,
  readRects,
  readString,
  renderFrontMatter,
  splitFrontMatter,
  trimHorizontal,
  trimWhitespaceAndNewlines,
} from "./sidecarText";
import {
  isHighlightColor,
  type HighlightRecord,
  type HighlightsDocument,
  type NoteRecord,
  type NotesDocument,
} from "./types";

const NOTE_KNOWN_KEYS = new Set([
  "id",
  "page",
  "cfi",
  "quote",
  "prefix",
  "suffix",
  "section",
  "created",
  "updated",
  "ai",
  "provider",
  "scope",
]);

function consumeNoteBlockBody(body: string[], startIndex: number): number {
  let index = startIndex;
  let consumedQuote = false;
  while (index < body.length && body[index].startsWith(">")) {
    consumedQuote = true;
    index += 1;
  }
  if (consumedQuote && index < body.length && trimHorizontal(body[index]).length === 0) {
    index += 1;
  }
  while (index < body.length) {
    const next = body[index];
    const trimmed = trimHorizontal(next);
    if (next.startsWith("## ") || next.startsWith("# ") || trimmed.startsWith("<!--")) {
      break;
    }
    if (trimmed.length === 0) {
      let peek = index + 1;
      while (peek < body.length && trimHorizontal(body[peek]).length === 0) {
        peek += 1;
      }
      if (
        peek >= body.length ||
        body[peek].startsWith(">") ||
        body[peek].startsWith("## ") ||
        body[peek].startsWith("# ") ||
        trimHorizontal(body[peek]).startsWith("<!--")
      ) {
        break;
      }
    }
    index += 1;
  }
  return index;
}

export function parseNotesDocument(text: string): NotesDocument {
  const { frontMatter, body, warnings } = splitFrontMatter(text);
  const entries: NoteRecord[] = [];
  const extraWarnings = [...warnings];
  let headingPage: number | undefined;
  let headingSection: string | undefined;
  let index = 0;

  while (index < body.length) {
    const line = body[index];
    if (line.startsWith("## ")) {
      const parsed = parseHeading(line);
      headingPage = parsed.page;
      headingSection = parsed.section;
      index += 1;
      continue;
    }
    if (line.startsWith("# ") || trimHorizontal(line).length === 0) {
      index += 1;
      continue;
    }
    const object = parseCommentObject(line);
    if (!object) {
      const trimmed = trimHorizontal(line);
      if (trimmed.startsWith("<!--")) {
        extraWarnings.push("Ignored a note block with no readable reader anchor.");
        index = consumeNoteBlockBody(body, index + 1);
      } else {
        extraWarnings.push("Ignored a note block with no reader anchor.");
        index = consumeNoteBlockBody(body, index);
      }
      continue;
    }
    index += 1;
    const quoteLines: string[] = [];
    while (index < body.length && body[index].startsWith(">")) {
      let quote = body[index].slice(1);
      if (quote.startsWith(" ")) quote = quote.slice(1);
      quoteLines.push(quote);
      index += 1;
    }
    if (index < body.length && trimHorizontal(body[index]).length === 0) {
      index += 1;
    }
    const prose: string[] = [];
    while (index < body.length) {
      const next = body[index];
      const nextTrimmed = trimHorizontal(next);
      if (
        next.startsWith("## ") ||
        next.startsWith("# ") ||
        nextTrimmed.startsWith("<!--") ||
        parseReaderComment(next) !== null
      ) {
        break;
      }
      prose.push(next);
      index += 1;
    }
    while (prose.length > 0 && trimHorizontal(prose[prose.length - 1]).length === 0) {
      prose.pop();
    }
    const note: NoteRecord = {
      id: readString(object, "id") ?? `n_${entries.length}`,
      quote: readString(object, "quote") ?? quoteLines.join("\n"),
      prefix: readString(object, "prefix") ?? "",
      suffix: readString(object, "suffix") ?? "",
      ai: readBool(object, "ai") ?? false,
      scope: readString(object, "scope") ?? "passage",
      body: trimWhitespaceAndNewlines(prose.join("\n")),
      extras: extractExtras(object, NOTE_KNOWN_KEYS),
    };
    const page = readInt(object, "page") ?? headingPage;
    if (page !== undefined) note.page = page;
    const cfi = readString(object, "cfi");
    if (cfi !== undefined) note.cfi = cfi;
    const section = readString(object, "section") ?? headingSection;
    if (section !== undefined) note.section = section;
    const created = readString(object, "created");
    if (created !== undefined) note.created = created;
    const updated = readString(object, "updated");
    if (updated !== undefined) note.updated = updated;
    const provider = readString(object, "provider");
    if (provider !== undefined) note.provider = provider;
    entries.push(note);
  }

  return {
    frontMatter: frontMatter ?? defaultFrontMatter("notes"),
    entries,
    warnings: extraWarnings,
  };
}

export function renderNotesDocument(document: NotesDocument): string {
  let out = renderFrontMatter(document.frontMatter, "notes");
  out += `\n\n# Notes · ${displayTitle(document.frontMatter.document)}\n`;
  const sorted = [...document.entries].sort((lhs, rhs) => {
    const lp = lhs.page ?? Number.MAX_SAFE_INTEGER;
    const rp = rhs.page ?? Number.MAX_SAFE_INTEGER;
    if (lp !== rp) return lp - rp;
    return compareCodePoints(lhs.id, rhs.id);
  });
  for (const note of sorted) {
    out += `\n## ${headingLocation(note.page, note.section)}\n`;
    out += `${readerComment(noteSidecarObject(note))}\n`;
    out += `${blockquote(note.quote)}\n\n`;
    if (note.body.length > 0) {
      out += note.body;
      if (!note.body.endsWith("\n")) out += "\n";
    }
  }
  return out;
}

/** `note` is intentionally absent here so it round-trips untouched via `extras`. */
const HIGHLIGHT_KNOWN_KEYS = new Set([
  "id",
  "color",
  "page",
  "cfi",
  "quote",
  "prefix",
  "suffix",
  "section",
  "rects",
]);

export function parseHighlightsDocument(text: string): HighlightsDocument {
  const { frontMatter, body, warnings } = splitFrontMatter(text);
  const entries: HighlightRecord[] = [];
  const extra = [...warnings];
  let headingPage: number | undefined;
  let headingSection: string | undefined;
  let index = 0;

  while (index < body.length) {
    const line = body[index];
    if (line.startsWith("## ")) {
      const parsed = parseHeading(line);
      headingPage = parsed.page;
      headingSection = parsed.section;
      index += 1;
      continue;
    }
    if (line.startsWith("# ") || trimHorizontal(line).length === 0) {
      index += 1;
      continue;
    }
    const object = parseCommentObject(line);
    if (!object) {
      const trimmed = trimHorizontal(line);
      if (trimmed.startsWith("<!--")) {
        extra.push("Ignored a highlight block with no readable reader anchor.");
        index += 1;
        while (index < body.length && body[index].startsWith(">")) {
          index += 1;
        }
      } else if (line.startsWith(">")) {
        extra.push("Ignored a highlight block with no reader anchor.");
        while (index < body.length && body[index].startsWith(">")) {
          index += 1;
        }
      } else {
        extra.push("Ignored a highlight block with no reader anchor.");
        while (index < body.length) {
          const next = body[index];
          const nextTrimmed = trimHorizontal(next);
          if (
            nextTrimmed.length === 0 ||
            next.startsWith("# ") ||
            next.startsWith("## ") ||
            next.startsWith(">") ||
            nextTrimmed.startsWith("<!--")
          ) {
            break;
          }
          index += 1;
        }
      }
      continue;
    }
    index += 1;
    const quoteLines: string[] = [];
    while (index < body.length && body[index].startsWith(">")) {
      let quote = body[index].slice(1);
      if (quote.startsWith(" ")) quote = quote.slice(1);
      quoteLines.push(quote);
      index += 1;
    }
    const color = readInt(object, "color");
    if (color === undefined || !isHighlightColor(color)) {
      extra.push("Ignored a highlight with a missing or invalid color.");
      continue;
    }
    const highlight: HighlightRecord = {
      id: readString(object, "id") ?? `h_${entries.length}`,
      color,
      quote: readString(object, "quote") ?? quoteLines.join("\n"),
      prefix: readString(object, "prefix") ?? "",
      suffix: readString(object, "suffix") ?? "",
      rects: readRects(object.rects),
      extras: extractExtras(object, HIGHLIGHT_KNOWN_KEYS),
    };
    const page = readInt(object, "page") ?? headingPage;
    if (page !== undefined) highlight.page = page;
    const cfi = readString(object, "cfi");
    if (cfi !== undefined) highlight.cfi = cfi;
    const section = readString(object, "section") ?? headingSection;
    if (section !== undefined) highlight.section = section;
    entries.push(highlight);
  }

  return {
    frontMatter: frontMatter ?? defaultFrontMatter("highlights"),
    entries,
    warnings: extra,
  };
}

export function renderHighlightsDocument(document: HighlightsDocument): string {
  let out = renderFrontMatter(document.frontMatter, "highlights");
  out += `\n\n# Highlights · ${displayTitle(document.frontMatter.document)}\n`;
  const sorted = [...document.entries].sort((lhs, rhs) => {
    const lp = lhs.page ?? Number.MAX_SAFE_INTEGER;
    const rp = rhs.page ?? Number.MAX_SAFE_INTEGER;
    if (lp !== rp) return lp - rp;
    return compareCodePoints(lhs.id, rhs.id);
  });
  let lastHeading: string | undefined;
  for (const highlight of sorted) {
    const heading = headingLocation(highlight.page, highlight.section);
    if (heading !== lastHeading) {
      out += `\n## ${heading}\n`;
      lastHeading = heading;
    }
    out += `${readerComment(highlightSidecarObject(highlight))}\n`;
    out += `${blockquote(highlight.quote)}\n`;
  }
  return out;
}
