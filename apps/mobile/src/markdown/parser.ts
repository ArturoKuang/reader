import {
  blocksPlainText,
  inlinesPlainText,
  isLetter,
  isNumber,
  parseInline,
} from "./inlineParser";
import type {
  MarkdownBlock,
  MarkdownCalloutFold,
  MarkdownColumnAlignment,
  MarkdownDocumentModel,
  MarkdownFrontMatter,
  MarkdownFrontMatterField,
  MarkdownHeading,
  MarkdownInline,
  MarkdownListItem,
  MarkdownSection,
  MarkdownWikiLink,
} from "./types";

export { blockPlainText, blocksPlainText, inlinePlainText, inlinesPlainText } from "./inlineParser";

/**
 * Offline CommonMark + GFM + Obsidian block parser ported from
 * `Packages/ReaderCore/Sources/ReaderCore/MarkdownParser.swift`.
 * Raw HTML is kept as literal text.
 */

export function markdownSlug(title: string): string {
  let result = "";
  for (const ch of title.toLowerCase().trim()) {
    if (isLetter(ch) || isNumber(ch) || ch === "-" || ch === "_") result += ch;
    else if (ch === " ") result += "-";
  }
  return result.length === 0 ? "section" : result;
}

function fileStem(fileName: string): string {
  const slash = Math.max(fileName.lastIndexOf("/"), fileName.lastIndexOf("\\"));
  const base = slash >= 0 ? fileName.slice(slash + 1) : fileName;
  const dot = base.lastIndexOf(".");
  return dot > 0 ? base.slice(0, dot) : base;
}

function expandingTabs(line: string): string {
  return line.replace(/\t/g, "    ");
}

function indentCount(line: string): number {
  let count = 0;
  while (count < line.length && line[count] === " ") count += 1;
  return count;
}

function dedent(line: string, columns: number): string {
  let index = 0;
  let left = columns;
  while (left > 0 && index < line.length && (line[index] === " " || line[index] === "\t")) {
    left -= line[index] === "\t" ? 4 : 1;
    index += 1;
  }
  return " ".repeat(Math.max(-left, 0)) + line.slice(index);
}

function unquote(raw: string): string {
  const value = raw.trim();
  if (value.length >= 2 && (value[0] === '"' || value[0] === "'") && value[value.length - 1] === value[0]) {
    return value.slice(1, -1);
  }
  return value;
}

function parseFrontMatter(lines: string[]): MarkdownFrontMatter {
  const fields: MarkdownFrontMatterField[] = [];
  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    if (fields.length > 0 && (trimmed === "-" || trimmed.startsWith("- "))) {
      fields[fields.length - 1].items.push(unquote(trimmed.slice(1)));
    } else if (!line.startsWith(" ") && trimmed.includes(":")) {
      const colon = trimmed.indexOf(":");
      const key = unquote(trimmed.slice(0, colon));
      let value = trimmed.slice(colon + 1).trim();
      let items: string[] = [];
      if (value.startsWith("[") && value.endsWith("]")) {
        items = value
          .slice(1, -1)
          .split(",")
          .map((part) => unquote(part))
          .filter((part) => part.length > 0);
        value = "";
      } else if (value === "|" || value === ">" || value === "|-" || value === ">-") {
        value = "";
      }
      fields.push({ key, value: unquote(value), items });
    } else if (fields.length > 0) {
      const prev = fields[fields.length - 1];
      prev.value = [prev.value, trimmed].filter(Boolean).join("\n");
    }
  }
  for (const field of fields) {
    if (field.items.length > 0) field.value = field.items.join(", ");
  }
  const titleField = fields.find((field) => field.key.toLowerCase() === "title");
  const title = titleField && titleField.value.length > 0 ? titleField.value : undefined;
  let tags: string[] = [];
  const tagsField = fields.find((field) => field.key.toLowerCase() === "tags" || field.key.toLowerCase() === "tag");
  if (tagsField) {
    tags = tagsField.items.length > 0 ? tagsField.items : tagsField.value.split(/[,\s]+/).filter(Boolean);
  }
  return { rawYAML: lines.join("\n"), fields, title, tags };
}

const ATX = /^ {0,3}(#{1,6})(?: +(.*?))? *$/;
const FENCE = /^( {0,3})(`{3,}|~{3,}) *([^`]*)$/;
const RULE = /^ {0,3}([-*_])(?: *\1){2,} *$/;
const MARKER = /^( {0,3})([-+*]|\d{1,9}[.)])(?:( +)(.*))?$/;
const QUOTE = /^ {0,3}> ?(.*)$/;
const FOOTNOTE = /^ {0,3}\[\^([^\]\s]+)\]: *(.*)$/;
const REFERENCE = /^ {0,3}\[([^\^\]][^\]]*)\]: *<?([^\s>]+)>?(?: +["'(](.*)["')])? *$/;
const DELIMITER_ROW = /^ {0,3}\|? *:?-+:? *(\| *:?-+:? *)*\|? *$/;
const CLOSING_HASHES = /^(.*?)(?:^| +)#+$/;
const CALLOUT_HEAD = /^\[!([A-Za-z-]+)\]([-+]?) *(.*)$/;
const SETEXT_RULE = /^ {0,3}(=+|-+) *$/;
const TASK_BOX = /^\[([ xX])\](?: +(.*))?$/;

function interrupts(line: string): boolean {
  if (ATX.test(line) || FENCE.test(line) || RULE.test(line) || QUOTE.test(line)) return true;
  if (line.trim().startsWith("$$")) return true;
  const item = MARKER.exec(line);
  if (item && (item[4] ?? "").length > 0) {
    const first = item[2][0];
    return !isNumber(first) || item[2].startsWith("1");
  }
  return false;
}

function tableCells(line: string): string[] {
  const parts: string[] = [""];
  let escaped = false;
  let wiki = 0;
  let previous = " ";
  for (const ch of line.trim()) {
    if (ch === "[" && previous === "[") wiki += 1;
    if (ch === "]" && previous === "]") wiki = Math.max(0, wiki - 1);
    if (ch === "|" && !escaped && wiki === 0) {
      parts.push("");
    } else {
      if (ch === "|" && escaped) parts[parts.length - 1] = parts[parts.length - 1].slice(0, -1);
      parts[parts.length - 1] += ch;
    }
    escaped = ch === "\\" && !escaped;
    previous = ch;
  }
  if (parts[0] === "") parts.shift();
  if (parts[parts.length - 1] === "") parts.pop();
  return parts.map((part) => part.trim());
}

export function parseMarkdown(source: string, fileName: string): MarkdownDocumentModel {
  const lines = source.replace(/\r\n/g, "\n").replace(/\r/g, "\n").replace(/\uFEFF/g, "").split("\n");
  let lineOffset = 0;
  let frontMatter: MarkdownFrontMatter | undefined;
  if (lines[0]?.trim() === "---") {
    const end = lines.findIndex((line, idx) => idx > 0 && (line.trim() === "---" || line.trim() === "..."));
    if (end > 0) {
      frontMatter = parseFrontMatter(lines.slice(1, end).map(expandingTabs));
      lineOffset = end + 1;
      lines.splice(0, end + 1);
    }
  }

  const slugs = new Set<string>();
  const footnotes: Record<string, MarkdownBlock[]> = {};
  const wikilinks: MarkdownWikiLink[] = [];
  const references: Record<string, readonly [string, string | undefined]> = {};

  const inline = (text: string): MarkdownInline[] => parseInline(text, references, wikilinks);

  const makeHeading = (level: number, text: string): MarkdownBlock => {
    const content = inline(text);
    const base = markdownSlug(inlinesPlainText(content));
    let id = base;
    let num = 1;
    while (slugs.has(id)) {
      id = `${base}-${num}`;
      num += 1;
    }
    slugs.add(id);
    return { kind: "heading", level, id, content };
  };

  const collectReferences = (docLines: string[]) => {
    let openFence: string | null = null;
    for (let idx = 0; idx < docLines.length; idx += 1) {
      const line = expandingTabs(docLines[idx]);
      if (openFence !== null) {
        if (line.trim().startsWith(openFence)) openFence = null;
      } else {
        const fenceMatch = FENCE.exec(line);
        if (fenceMatch) {
          openFence = fenceMatch[2];
        } else {
          const refMatch = REFERENCE.exec(line);
          if (refMatch) {
            references[refMatch[1].toLowerCase()] = [refMatch[2], refMatch[3] || undefined];
            docLines[idx] = "";
          }
        }
      }
    }
  };

  const displayMath = (flat: string[], indexRef: { i: number }): string | null => {
    const first = flat[indexRef.i].trim().slice(2);
    const close = first.indexOf("$$");
    if (close >= 0) {
      if (first.slice(close + 2).length > 0) return null;
      indexRef.i += 1;
      return first.slice(0, close).trim();
    }
    const body = [first];
    let j = indexRef.i + 1;
    while (j < flat.length) {
      const trimmed = flat[j].trim();
      if (trimmed.endsWith("$$")) {
        body.push(trimmed.slice(0, -2));
        indexRef.i = j + 1;
        return body.join("\n").trim();
      }
      body.push(flat[j]);
      j += 1;
    }
    return null;
  };

  const parseList = (rawLines: string[], flat: string[], indexRef: { i: number }, depth: number): MarkdownBlock => {
    const first = MARKER.exec(flat[indexRef.i]);
    if (!first || !first[2]) {
      indexRef.i += 1;
      return { kind: "paragraph", content: [] };
    }
    const ordered = isNumber(first[2][0]);
    const kindChar = first[2][first[2].length - 1];
    const items: MarkdownListItem[] = [];
    let tight = true;
    while (indexRef.i < rawLines.length) {
      const found = MARKER.exec(flat[indexRef.i]);
      if (!found || found[2][found[2].length - 1] !== kindChar || RULE.test(flat[indexRef.i])) break;
      const spaces = found[3] ?? "";
      const rest = found[4] ?? "";
      const width = found[1].length + found[2].length + (spaces.length > 4 || spaces.length === 0 ? 1 : spaces.length);
      const body: string[] = [spaces.length > 4 ? spaces.slice(1) + rest : rest];
      indexRef.i += 1;
      let blank = false;
      while (indexRef.i < rawLines.length) {
        const line = flat[indexRef.i];
        if (line.trim().length === 0) {
          blank = true;
          body.push("");
        } else if (indentCount(line) >= width) {
          if (blank && indentCount(line) === width && body.some((entry) => entry.length > 0)) tight = false;
          blank = false;
          body.push(dedent(rawLines[indexRef.i], width));
        } else if (!blank && !interrupts(line) && !MARKER.test(line)) {
          body.push(rawLines[indexRef.i]);
        } else {
          break;
        }
        indexRef.i += 1;
      }
      if (blank && indexRef.i < rawLines.length) {
        const next = MARKER.exec(flat[indexRef.i]);
        if (next && next[2][next[2].length - 1] === kindChar) tight = false;
      }
      let task: boolean | undefined;
      const box = TASK_BOX.exec(body[0]);
      if (box) {
        task = box[1] !== " ";
        body[0] = box[2] ?? "";
      }
      items.push({ task, blocks: parseBlocks(body, depth + 1).map(([block]) => block) });
    }
    const start = ordered ? Number.parseInt(first[2].slice(0, -1), 10) || 1 : 1;
    return { kind: "list", ordered, start, tight, items };
  };

  const parseBlocks = (input: string[], depth: number): [MarkdownBlock, number][] => {
    if (depth > 24) return [[{ kind: "paragraph", content: [{ kind: "text", value: input.join("\n") }] }, 0]];
    const rawLines = [...input];
    if (depth === 0) collectReferences(rawLines);
    const flat = rawLines.map(expandingTabs);
    const result: [MarkdownBlock, number][] = [];
    const indexRef = { i: 0 };

    while (indexRef.i < rawLines.length) {
      const line = flat[indexRef.i];
      const start = indexRef.i;
      const trimmed = line.trim();
      if (trimmed.length === 0) {
        indexRef.i += 1;
        continue;
      }
      if (indentCount(line) >= 4) {
        const code: string[] = [];
        while (indexRef.i < rawLines.length && (indentCount(flat[indexRef.i]) >= 4 || flat[indexRef.i].trim().length === 0)) {
          code.push(dedent(rawLines[indexRef.i], 4));
          indexRef.i += 1;
        }
        while (code.length > 0 && code[code.length - 1].trim().length === 0) code.pop();
        result.push([{ kind: "code", text: code.join("\n") }, start]);
      } else if (FENCE.test(line)) {
        const open = FENCE.exec(line)!;
        const fenceChar = open[2][0];
        const code: string[] = [];
        indexRef.i += 1;
        while (indexRef.i < rawLines.length) {
          const close = flat[indexRef.i].trim();
          if (
            indentCount(flat[indexRef.i]) < 4 &&
            close.startsWith(open[2]) &&
            [...close].every((ch) => ch === fenceChar)
          ) {
            indexRef.i += 1;
            break;
          }
          code.push(dedent(rawLines[indexRef.i], open[1].length));
          indexRef.i += 1;
        }
        const language = open[3].trim().split(/\s+/)[0] || undefined;
        result.push([{ kind: "code", language, text: code.join("\n") }, start]);
      } else if (trimmed.startsWith("$$")) {
        const math = displayMath(flat, indexRef);
        if (math !== null) {
          result.push([{ kind: "math", tex: math }, start]);
          continue;
        }
        const text = [line];
        indexRef.i += 1;
        result.push([{ kind: "paragraph", content: inline(text.join("\n").replace(/ +$/, "")) }, start]);
      } else if (ATX.test(line)) {
        const found = ATX.exec(line)!;
        let text = found[2] ?? "";
        const closing = CLOSING_HASHES.exec(text);
        if (closing) text = closing[1];
        result.push([makeHeading(found[1].length, text), start]);
        indexRef.i += 1;
      } else if (RULE.test(line)) {
        result.push([{ kind: "thematicBreak" }, start]);
        indexRef.i += 1;
      } else if (QUOTE.test(line)) {
        const inner: string[] = [];
        while (indexRef.i < rawLines.length) {
          if (QUOTE.test(flat[indexRef.i])) {
            const mark = rawLines[indexRef.i].indexOf(">");
            inner.push(dedent(rawLines[indexRef.i].slice(mark + 1), 1));
          } else if (
            flat[indexRef.i].trim().length > 0 &&
            inner.length > 0 &&
            inner[inner.length - 1].trim().length > 0 &&
            !interrupts(flat[indexRef.i])
          ) {
            inner.push(rawLines[indexRef.i]);
          } else {
            break;
          }
          indexRef.i += 1;
        }
        const head = CALLOUT_HEAD.exec(expandingTabs(inner[0] ?? ""));
        if (head) {
          const calloutType = head[1].toLowerCase();
          const title: MarkdownInline[] =
            head[3].length === 0
              ? [{ kind: "text", value: calloutType.charAt(0).toUpperCase() + calloutType.slice(1) }]
              : inline(head[3]);
          const fold: MarkdownCalloutFold = head[2] === "-" ? "collapsed" : head[2] === "+" ? "expanded" : "fixed";
          const body = parseBlocks(inner.slice(1), depth + 1).map(([block]) => block);
          result.push([{ kind: "callout", calloutType, title, fold, blocks: body }, start]);
        } else {
          result.push([{ kind: "blockquote", blocks: parseBlocks(inner, depth + 1).map(([block]) => block) }, start]);
        }
      } else if (FOOTNOTE.test(line)) {
        const found = FOOTNOTE.exec(line)!;
        const body = [found[2]];
        indexRef.i += 1;
        while (indexRef.i < rawLines.length) {
          if (indentCount(flat[indexRef.i]) >= 2) {
            body.push(dedent(rawLines[indexRef.i], 4));
          } else if (
            flat[indexRef.i].trim().length === 0 &&
            indexRef.i + 1 < rawLines.length &&
            indentCount(flat[indexRef.i + 1]) >= 2
          ) {
            body.push("");
          } else if (
            flat[indexRef.i].trim().length > 0 &&
            body[body.length - 1].length > 0 &&
            !interrupts(flat[indexRef.i]) &&
            !FOOTNOTE.test(flat[indexRef.i])
          ) {
            body.push(rawLines[indexRef.i]);
          } else {
            break;
          }
          indexRef.i += 1;
        }
        footnotes[found[1]] = parseBlocks(body, depth + 1).map(([block]) => block);
      } else if (MARKER.test(line)) {
        result.push([parseList(rawLines, flat, indexRef, depth), start]);
      } else if (
        trimmed.includes("|") &&
        indexRef.i + 1 < rawLines.length &&
        flat[indexRef.i + 1].includes("-") &&
        DELIMITER_ROW.test(flat[indexRef.i + 1]) &&
        tableCells(line).length === tableCells(flat[indexRef.i + 1]).length
      ) {
        const alignments: MarkdownColumnAlignment[] = tableCells(flat[indexRef.i + 1]).map((cell) => {
          const left = cell.startsWith(":");
          const right = cell.endsWith(":");
          if (left && right) return "center";
          if (left) return "left";
          if (right) return "right";
          return "none";
        });
        const header = tableCells(line).map((cell) => inline(cell));
        const rows: MarkdownInline[][][] = [];
        indexRef.i += 2;
        while (indexRef.i < rawLines.length && flat[indexRef.i].includes("|") && !interrupts(flat[indexRef.i])) {
          const row = tableCells(flat[indexRef.i])
            .slice(0, header.length)
            .map((cell) => inline(cell));
          while (row.length < header.length) row.push([]);
          rows.push(row);
          indexRef.i += 1;
        }
        result.push([{ kind: "table", alignments, header, rows }, start]);
      } else {
        const text = [line];
        indexRef.i += 1;
        let level = 0;
        while (indexRef.i < rawLines.length && flat[indexRef.i].trim().length > 0) {
          const setext = SETEXT_RULE.exec(flat[indexRef.i]);
          if (setext) {
            level = setext[1].startsWith("=") ? 1 : 2;
            indexRef.i += 1;
            break;
          }
          if (interrupts(flat[indexRef.i])) break;
          text.push(flat[indexRef.i]);
          indexRef.i += 1;
        }
        const joined = text
          .map((item) => item.replace(/^ +/, ""))
          .join("\n")
          .replace(/ +$/, "");
        result.push([level > 0 ? makeHeading(level, joined) : { kind: "paragraph", content: inline(joined) }, start]);
      }
    }
    return result;
  };

  const top = parseBlocks(lines, 0);
  const sections: MarkdownSection[] = [];
  const headings: MarkdownHeading[] = [];
  let current: { anchor: string; title: string; level: number; blocks: MarkdownBlock[] } = {
    anchor: "md-preamble",
    title: "",
    level: 0,
    blocks: [],
  };

  const flush = () => {
    if (current.level === 0 && current.blocks.length === 0) return;
    sections.push({
      index: sections.length,
      anchorID: current.anchor,
      title: current.title,
      level: current.level,
      blocks: current.blocks,
      plainText: blocksPlainText(current.blocks),
    });
  };

  for (const [block, line] of top) {
    if (block.kind === "heading") {
      flush();
      const headingTitle = inlinesPlainText(block.content).trim();
      current = { anchor: block.id, title: headingTitle, level: block.level, blocks: [block] };
      headings.push({
        id: block.id,
        level: block.level,
        title: headingTitle,
        sourceLine: line + lineOffset + 1,
        sectionIndex: sections.length,
      });
    } else {
      current.blocks.push(block);
    }
  }
  flush();

  const title = frontMatter?.title ?? headings.find((heading) => heading.level === 1)?.title ?? fileStem(fileName);
  if (sections.length > 0 && sections[0].level === 0) sections[0].title = title;

  return { title, frontMatter, headings, sections, footnotes, wikilinks };
}
