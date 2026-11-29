import {
  compareCodePoints,
  lookupSidecarObject,
  markSidecarObject,
  parseReaderComment,
  readerComment,
  wordMetaSidecarObject,
} from "./sidecar";
import {
  blockquote,
  defaultFrontMatter,
  displayTitle,
  extractExtras,
  headingLocation,
  parseCommentObject,
  readBool,
  readInt,
  readNumber,
  readString,
  renderFrontMatter,
  splitFrontMatter,
  trimHorizontal,
  trimWhitespaceAndNewlines,
  type JsonObject,
} from "./sidecarText";
import type {
  LookupRecord,
  MarkRecord,
  MarkScope,
  MarksDocument,
  ReadingPosition,
  WordRecord,
  WordsDocument,
} from "./types";

const WORD_KNOWN_KEYS = new Set(["id", "learned", "pronunciation", "partOfSpeech"]);
const LOOKUP_KNOWN_KEYS = new Set([
  "lookup",
  "id",
  "page",
  "cfi",
  "quote",
  "prefix",
  "suffix",
  "section",
  "sentence",
  "date",
]);

interface ParsedBullet {
  page?: number;
  section?: string;
  date: string;
  sentence: string;
}

function parseBullet(line: string): ParsedBullet | null {
  let text = trimHorizontal(line);
  if (!text.startsWith("- ")) return null;
  text = text.slice(2);
  let sentence = "";
  const quoteIdx = text.lastIndexOf(' · "');
  if (quoteIdx >= 0) {
    sentence = text.slice(quoteIdx + 4);
    if (sentence.endsWith('"')) sentence = sentence.slice(0, -1);
    sentence = sentence.replace(/\*\*/g, "");
    text = text.slice(0, quoteIdx);
  }
  const parts = text.split(" · ").map((part) => trimHorizontal(part));
  let page: number | undefined;
  let section: string | undefined;
  let date = "";
  if (parts.length > 0 && parts[0].startsWith("p. ")) {
    const digitsMatch = /^\d+/.exec(parts[0].slice(3));
    if (digitsMatch) page = Number.parseInt(digitsMatch[0], 10);
  }
  if (parts.length >= 3) {
    section = parts[1];
    date = parts[2];
  } else if (parts.length === 2) {
    date = parts[1];
  }
  return { page, section, date, sentence };
}

function followingComment(lines: string[], index: number): boolean {
  let next = index + 1;
  while (next < lines.length && trimHorizontal(lines[next]).length === 0) {
    next += 1;
  }
  if (next >= lines.length) return false;
  return parseReaderComment(lines[next]) !== null;
}

function previousBullet(lines: string[], index: number): string | undefined {
  let previous = index - 1;
  while (previous >= 0 && trimHorizontal(lines[previous]).length === 0) {
    previous -= 1;
  }
  if (previous < 0) return undefined;
  const line = trimHorizontal(lines[previous]);
  return line.startsWith("- ") ? line : undefined;
}

function splitWordProse(lines: string[]): {
  definition: string;
  explanation?: string;
  provider?: string;
} {
  const definition: string[] = [];
  let explanation: string | undefined;
  let provider: string | undefined;
  for (const line of lines) {
    const trimmed = trimHorizontal(line);
    if (trimmed.startsWith("In context (")) {
      const close = trimmed.indexOf(")");
      if (close >= 0) {
        provider = trimmed.slice("In context (".length, close);
        let rest = trimHorizontal(trimmed.slice(close + 1));
        if (rest.startsWith(":")) rest = trimHorizontal(rest.slice(1));
        explanation = rest;
        continue;
      }
    }
    if (trimmed.length > 0) definition.push(trimmed);
  }
  return { definition: definition.join("\n"), explanation, provider };
}

function parseLookup(object: JsonObject, bulletLine: string | undefined, fallbackIdx: number): LookupRecord {
  const parsed = bulletLine !== undefined ? parseBullet(bulletLine) : null;
  const lookup: LookupRecord = {
    id: readString(object, "lookup") ?? readString(object, "id") ?? `l_${fallbackIdx}`,
    quote: readString(object, "quote") ?? "",
    prefix: readString(object, "prefix") ?? "",
    suffix: readString(object, "suffix") ?? "",
    sentence: readString(object, "sentence") ?? parsed?.sentence ?? "",
    date: readString(object, "date") ?? parsed?.date ?? "",
    extras: extractExtras(object, LOOKUP_KNOWN_KEYS),
  };
  const page = readInt(object, "page") ?? parsed?.page;
  if (page !== undefined) lookup.page = page;
  const cfi = readString(object, "cfi");
  if (cfi !== undefined) lookup.cfi = cfi;
  const section = readString(object, "section") ?? parsed?.section;
  if (section !== undefined) lookup.section = section;
  return lookup;
}

function parseWordSection(word: string, lines: string[], warnings: string[]): WordRecord | null {
  let meta: JsonObject | null = null;
  const lookups: LookupRecord[] = [];
  const prose: string[] = [];
  let index = 0;

  while (index < lines.length) {
    const line = lines[index];
    const trimmed = trimHorizontal(line);
    const object = parseCommentObject(line);
    if (object) {
      if (
        object.lookup !== undefined ||
        (meta !== null && object.quote !== undefined && object.id === undefined)
      ) {
        lookups.push(parseLookup(object, previousBullet(lines, index), lookups.length));
      } else if (meta === null) {
        meta = object;
      } else {
        lookups.push(parseLookup(object, previousBullet(lines, index), lookups.length));
      }
      index += 1;
      continue;
    }
    if (trimmed.startsWith("- ") && !followingComment(lines, index)) {
      warnings.push(`Ignored a word sighting with no reader anchor: ${trimmed}`);
      index += 1;
      let peek = index;
      while (peek < lines.length && trimHorizontal(lines[peek]).length === 0) {
        peek += 1;
      }
      if (peek < lines.length && trimHorizontal(lines[peek]).startsWith("<!--")) {
        index = peek + 1;
      }
      continue;
    }
    if (trimmed.startsWith("<!--")) {
      if (meta !== null) {
        warnings.push(`Ignored a malformed reader anchor in ${word}.`);
      }
      index += 1;
      continue;
    }
    if (!trimmed.startsWith("- ")) {
      prose.push(line);
    }
    index += 1;
  }

  if (meta === null) {
    warnings.push(`Ignored ${word}: the entry has no reader anchor.`);
    return null;
  }

  const { definition, explanation, provider } = splitWordProse(prose);
  const record: WordRecord = {
    id: readString(meta, "id") ?? `w_${word}`,
    word,
    definition,
    learned: readBool(meta, "learned") ?? false,
    lookups,
    extras: extractExtras(meta, WORD_KNOWN_KEYS),
  };
  if (explanation !== undefined) record.explanation = explanation;
  if (provider !== undefined) record.explanationProvider = provider;
  const pronunciation = readString(meta, "pronunciation");
  if (pronunciation !== undefined) record.pronunciation = pronunciation;
  const partOfSpeech = readString(meta, "partOfSpeech");
  if (partOfSpeech !== undefined) record.partOfSpeech = partOfSpeech;
  return record;
}

export function parseWordsDocument(text: string): WordsDocument {
  const { frontMatter, body, warnings } = splitFrontMatter(text);
  const entries: WordRecord[] = [];
  const extra = [...warnings];
  const sections: { heading: string; lines: string[] }[] = [];
  let current: { heading: string; lines: string[] } | null = null;

  for (const line of body) {
    if (line.startsWith("## ")) {
      if (current) sections.push(current);
      current = { heading: line, lines: [] };
    } else if (line.startsWith("# ")) {
      continue;
    } else {
      if (!current) current = { heading: "", lines: [] };
      current.lines.push(line);
    }
  }
  if (current) sections.push(current);

  for (const section of sections) {
    if (!section.heading.startsWith("## ")) {
      if (section.lines.some((line) => trimHorizontal(line).length > 0)) {
        extra.push("Ignored a word block with no reader anchor.");
      }
      continue;
    }
    const word = trimHorizontal(section.heading.slice(3));
    const entry = parseWordSection(word, section.lines, extra);
    if (entry) entries.push(entry);
  }

  return {
    frontMatter: frontMatter ?? defaultFrontMatter("words"),
    entries,
    warnings: extra,
  };
}

function displayDate(raw: string): string {
  if (raw.length >= 16 && raw.includes("T")) {
    return `${raw.slice(0, 10)} ${raw.slice(11, 16)}`;
  }
  return raw;
}

function emphasize(word: string, sentence: string): string {
  if (word.length === 0) return sentence;
  const idx = sentence.indexOf(word);
  if (idx < 0) return sentence;
  return `${sentence.slice(0, idx)}**${word}**${sentence.slice(idx + word.length)}`;
}

function renderLookupBullet(word: string, lookup: LookupRecord): string {
  const location =
    lookup.page !== undefined ? `p. ${lookup.page}` : (lookup.cfi ?? "unknown");
  const section = lookup.section ?? "";
  const date = displayDate(lookup.date);
  const target = lookup.quote.length > 0 ? lookup.quote : word;
  const baseSentence =
    lookup.sentence.length === 0 ? `${lookup.prefix}${target}${lookup.suffix}` : lookup.sentence;
  const sentence = emphasize(target, baseSentence);
  const pieces = [location];
  if (section.length > 0) pieces.push(section);
  if (date.length > 0) pieces.push(date);
  pieces.push(`"${sentence}"`);
  return pieces.join(" · ");
}

export function renderWordsDocument(document: WordsDocument): string {
  let out = renderFrontMatter(document.frontMatter, "words");
  out += `\n\n# Words · ${displayTitle(document.frontMatter.document)}\n`;
  const sorted = [...document.entries].sort((lhs, rhs) => {
    const lp = lhs.lookups[0]?.page ?? Number.MAX_SAFE_INTEGER;
    const rp = rhs.lookups[0]?.page ?? Number.MAX_SAFE_INTEGER;
    if (lp !== rp) return lp - rp;
    return lhs.word.toLowerCase().localeCompare(rhs.word.toLowerCase(), "en");
  });
  for (const word of sorted) {
    out += `\n## ${word.word}\n`;
    out += `${readerComment(wordMetaSidecarObject(word))}\n`;
    out += `${trimWhitespaceAndNewlines(word.definition)}\n`;
    if (word.explanation !== undefined && word.explanation.length > 0) {
      const provider = word.explanationProvider ?? "AI";
      out += `\nIn context (${provider}): ${word.explanation}\n`;
    }
    for (const lookup of word.lookups) {
      out += `\n- ${renderLookupBullet(word.word, lookup)}\n`;
      out += `  ${readerComment(lookupSidecarObject(lookup))}\n`;
    }
  }
  return out;
}

const MARK_KNOWN_KEYS = new Set([
  "id",
  "symbol",
  "scope",
  "page",
  "scrollY",
  "zoom",
  "pdfX",
  "pdfY",
  "cfi",
  "section",
  "quote",
  "prefix",
  "suffix",
  "bookFingerprint",
  "bookPath",
  "document",
  "setAt",
]);

function markScopeForSymbol(symbol: string): MarkScope {
  const chars = [...symbol];
  if (chars.length === 1 && /^\p{Lu}$/u.test(chars[0])) {
    return "global";
  }
  return "local";
}

export function parseMarksDocument(text: string, forcedScope?: MarkScope): MarksDocument {
  const { frontMatter, body, warnings } = splitFrontMatter(text);
  const entries: MarkRecord[] = [];
  const extra = [...warnings];
  let inSection = false;
  let sectionHasMark = false;
  let sectionWarned = false;
  let sectionHasNonBlank = false;

  const finishSection = (): void => {
    if (inSection && !sectionHasMark && !sectionWarned && sectionHasNonBlank) {
      extra.push("Ignored a mark block with no reader anchor.");
    }
  };

  let index = 0;
  while (index < body.length) {
    const line = body[index];
    const trimmed = trimHorizontal(line);
    if (line.startsWith("## ")) {
      finishSection();
      inSection = true;
      sectionHasMark = false;
      sectionWarned = false;
      sectionHasNonBlank = false;
      index += 1;
      continue;
    }
    if (line.startsWith("# ") || trimmed.length === 0) {
      index += 1;
      continue;
    }
    const object = parseCommentObject(line);
    if (object) {
      const symbol = readString(object, "symbol");
      if (symbol === undefined || symbol.length === 0) {
        extra.push("Ignored a mark with no symbol.");
        sectionWarned = true;
        index += 1;
        continue;
      }
      const scope: MarkScope =
        forcedScope ??
        (readString(object, "scope") === "global" ? "global" : markScopeForSymbol(symbol));
      const position: ReadingPosition = {};
      const page = readInt(object, "page");
      if (page !== undefined) position.page = page;
      const scrollY = readNumber(object, "scrollY");
      if (scrollY !== undefined) position.scrollY = scrollY;
      const zoom = readNumber(object, "zoom");
      if (zoom !== undefined) position.zoom = zoom;
      const pdfX = readNumber(object, "pdfX");
      if (pdfX !== undefined) position.pdfX = pdfX;
      const pdfY = readNumber(object, "pdfY");
      if (pdfY !== undefined) position.pdfY = pdfY;
      const cfi = readString(object, "cfi");
      if (cfi !== undefined) position.cfi = cfi;
      const section = readString(object, "section");
      if (section !== undefined) position.section = section;
      const quote = readString(object, "quote");
      if (quote !== undefined) position.quote = quote;
      const prefix = readString(object, "prefix");
      if (prefix !== undefined) position.prefix = prefix;
      const suffix = readString(object, "suffix");
      if (suffix !== undefined) position.suffix = suffix;

      const mark: MarkRecord = {
        id: readString(object, "id") ?? `m_${symbol}`,
        symbol,
        scope,
        position,
        setAt: readString(object, "setAt") ?? "",
        extras: extractExtras(object, MARK_KNOWN_KEYS),
      };
      const bookFingerprint = readString(object, "bookFingerprint");
      if (bookFingerprint !== undefined) mark.bookFingerprint = bookFingerprint;
      const bookPath = readString(object, "bookPath");
      if (bookPath !== undefined) mark.bookPath = bookPath;
      const documentTitle = readString(object, "document");
      if (documentTitle !== undefined) mark.documentTitle = documentTitle;

      entries.push(mark);
      sectionHasMark = true;
      index += 1;
      continue;
    }
    if (trimmed.startsWith("<!--")) {
      extra.push("Ignored a mark block with no readable reader anchor.");
      sectionWarned = true;
      index += 1;
      continue;
    }
    if (inSection) {
      sectionHasNonBlank = true;
      index += 1;
    } else {
      extra.push("Ignored a mark block with no reader anchor.");
      while (index < body.length) {
        const next = body[index];
        const nextTrimmed = trimHorizontal(next);
        if (
          nextTrimmed.length === 0 ||
          next.startsWith("# ") ||
          next.startsWith("## ") ||
          nextTrimmed.startsWith("<!--")
        ) {
          break;
        }
        index += 1;
      }
    }
  }
  finishSection();

  return {
    frontMatter: frontMatter ?? defaultFrontMatter("marks"),
    entries,
    warnings: extra,
  };
}

export function renderMarksDocument(document: MarksDocument): string {
  let out = renderFrontMatter(document.frontMatter, "marks");
  const title =
    document.frontMatter.document === "global"
      ? "All books"
      : displayTitle(document.frontMatter.document);
  out += `\n\n# Marks · ${title}\n`;
  const sorted = [...document.entries].sort((lhs, rhs) => compareCodePoints(lhs.symbol, rhs.symbol));
  for (const mark of sorted) {
    out += `\n## ${mark.symbol}\n`;
    out += `${readerComment(markSidecarObject(mark))}\n`;
    if (mark.position.quote !== undefined && mark.position.quote.length > 0) {
      out += `${blockquote(mark.position.quote)}\n`;
    }
    out += `\n${headingLocation(mark.position.page, mark.position.section)}\n`;
  }
  return out;
}
