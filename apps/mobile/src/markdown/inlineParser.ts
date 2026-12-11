import { renderLatexMath } from "./latexMath";
import { wikiLinkDisplayText, type MarkdownBlock, type MarkdownInline, type MarkdownWikiLink } from "./types";

/**
 * Inline Markdown parser and plain-text helpers ported from
 * `Packages/ReaderCore/Sources/ReaderCore/MarkdownParser.swift`.
 */

export function inlinePlainText(node: MarkdownInline): string {
  switch (node.kind) {
    case "text":
    case "code":
      return node.value;
    case "emphasis":
    case "strong":
    case "strikethrough":
    case "link":
      return inlinesPlainText(node.children);
    case "image":
      return node.alt;
    case "wikilink":
      return node.link.isEmbed ? "" : wikiLinkDisplayText(node.link);
    case "math":
      return renderLatexMath(node.tex, node.display).spokenText;
    case "footnoteReference":
      return "";
    case "softBreak":
      return " ";
    case "lineBreak":
      return "\n";
  }
}

export function inlinesPlainText(nodes: readonly MarkdownInline[]): string {
  return nodes.map(inlinePlainText).join("");
}

export function blockPlainText(block: MarkdownBlock): string {
  switch (block.kind) {
    case "heading":
    case "paragraph":
      return inlinesPlainText(block.content);
    case "blockquote":
      return blocksPlainText(block.blocks);
    case "callout":
      return [inlinesPlainText(block.title), blocksPlainText(block.blocks)].filter(Boolean).join("\n");
    case "list":
      return block.items.map((item) => blocksPlainText(item.blocks)).join("\n");
    case "table":
      return [block.header, ...block.rows].map((row) => row.map(inlinesPlainText).join("\t")).join("\n");
    case "code":
      return block.text;
    case "math":
      return renderLatexMath(block.tex, true).spokenText;
    case "thematicBreak":
      return "";
  }
}

export function blocksPlainText(blocks: readonly MarkdownBlock[]): string {
  return blocks.map(blockPlainText).filter(Boolean).join("\n");
}

export function isLetter(ch: string): boolean {
  return /\p{L}/u.test(ch);
}

export function isNumber(ch: string): boolean {
  return /\p{N}/u.test(ch);
}

export function isWhitespace(ch: string): boolean {
  return /\s/u.test(ch);
}

function isAsciiPunctOrSymbol(ch: string): boolean {
  const code = ch.charCodeAt(0);
  if (ch.length !== 1 || code >= 128) return false;
  return (code >= 33 && code <= 47) || (code >= 58 && code <= 64) || (code >= 91 && code <= 96) || (code >= 123 && code <= 126);
}

const INLINE_LINK_TITLE = /^(.*?)[ \n]+["'](.*)["']$/;
const AUTOLINK = /^(https?:\/\/|mailto:)[^\s<>]+$/;

export function parseInline(
  text: string,
  references: Record<string, readonly [string, string | undefined]>,
  wikilinks: MarkdownWikiLink[],
): MarkdownInline[] {
  const c = [...text];

  const starts = (token: string, at: number, end: number): boolean => {
    if (at + token.length > end) return false;
    for (let k = 0; k < token.length; k += 1) {
      if (c[at + k] !== token[k]) return false;
    }
    return true;
  };

  const find = (token: string, from: number, end: number): number | null => {
    for (let idx = from; idx < end; idx += 1) {
      if (starts(token, idx, end)) return idx;
    }
    return null;
  };

  const run = (at: number, end: number): number => {
    let idx = at;
    while (idx < end && c[idx] === c[at]) idx += 1;
    return idx - at;
  };

  const codeEnd = (at: number, end: number): number | null => {
    const len = run(at, end);
    let idx = at + len;
    while (idx < end) {
      if (c[idx] === "`") {
        const next = run(idx, end);
        if (next === len) return idx + next;
        idx += next;
      } else {
        idx += 1;
      }
    }
    return null;
  };

  const closer = (delim: string, count: number, from: number, end: number): number | null => {
    let idx = from;
    while (idx < end) {
      if (c[idx] === "\\") {
        idx += 2;
        continue;
      }
      if (c[idx] === "`") {
        const after = codeEnd(idx, end);
        if (after !== null) {
          idx = after;
          continue;
        }
      }
      if (c[idx] === delim) {
        const len = run(idx, end);
        const after = idx + len;
        const flanking = idx > from && !isWhitespace(c[idx - 1]);
        const intraword = delim === "_" && after < end && (isLetter(c[after]) || isNumber(c[after]));
        if (flanking && !intraword && (len === count || (len >= 3 && count < len))) {
          return after - count;
        }
        idx = after;
        continue;
      }
      idx += 1;
    }
    return null;
  };

  const bracketEnd = (open: number, end: number, left: string, right: string): number | null => {
    let depth = 0;
    let idx = open;
    while (idx < end) {
      if (c[idx] === "\\") {
        idx += 2;
        continue;
      }
      if (c[idx] === "`") {
        const after = codeEnd(idx, end);
        if (after !== null) {
          idx = after;
          continue;
        }
      }
      if (c[idx] === left) depth += 1;
      if (c[idx] === right) {
        depth -= 1;
        if (depth === 0) return idx;
      }
      idx += 1;
    }
    return null;
  };

  const parseRange = (from: number, end: number, depth: number): MarkdownInline[] => {
    if (depth > 16) return [{ kind: "text", value: c.slice(from, end).join("") }];
    const out: MarkdownInline[] = [];
    let buf = "";
    let i = from;

    const emit = (node: MarkdownInline) => {
      if (buf.length > 0) {
        out.push({ kind: "text", value: buf });
        buf = "";
      }
      out.push(node);
    };

    while (i < end) {
      const ch = c[i];
      if (ch === "\\" && i + 1 < end) {
        if (c[i + 1] === "\n") {
          emit({ kind: "lineBreak" });
          i += 2;
          continue;
        }
        if (isAsciiPunctOrSymbol(c[i + 1])) {
          buf += c[i + 1];
          i += 2;
          continue;
        }
      }
      if (ch === "\n") {
        const hard = buf.endsWith("  ");
        buf = buf.replace(/ +$/, "");
        emit({ kind: hard ? "lineBreak" : "softBreak" });
        i += 1;
        continue;
      }
      if (ch === "`") {
        const len = run(i, end);
        const after = codeEnd(i, end);
        if (after !== null) {
          let code = c.slice(i + len, after - len).join("").replace(/\n/g, " ");
          if (code.length > 1 && code.startsWith(" ") && code.endsWith(" ") && code.trim().length > 0) {
            code = code.slice(1, -1);
          }
          emit({ kind: "code", value: code });
          i = after;
        } else {
          buf += c.slice(i, i + len).join("");
          i += len;
        }
        continue;
      }
      if (ch === "$") {
        if (starts("$$", i, end)) {
          const close = find("$$", i + 2, end);
          if (close !== null && close > i + 2) {
            emit({ kind: "math", tex: c.slice(i + 2, close).join("").trim(), display: true });
            i = close + 2;
          } else {
            buf += "$$";
            i += 2;
          }
          continue;
        }
        if (i + 1 < end && !isWhitespace(c[i + 1])) {
          let j = i + 1;
          while (j < end && c[j] !== "$") j += c[j] === "\\" ? 2 : 1;
          if (j < end && !isWhitespace(c[j - 1]) && !(j + 1 < end && isNumber(c[j + 1]))) {
            emit({ kind: "math", tex: c.slice(i + 1, j).join(""), display: false });
            i = j + 1;
            continue;
          }
        }
      }
      const embed = starts("![[", i, end);
      if (embed || starts("[[", i, end)) {
        const open = i + (embed ? 3 : 2);
        const close = find("]]", open, end);
        if (close !== null) {
          const body = c.slice(open, close).join("");
          if (body.length > 0 && !body.includes("[") && !body.includes("\n")) {
            const pipe = body.indexOf("|");
            const left = pipe >= 0 ? body.slice(0, pipe) : body;
            const alias = pipe >= 0 ? body.slice(pipe + 1).trim() : undefined;
            const hash = left.indexOf("#");
            const target = (hash >= 0 ? left.slice(0, hash) : left).trim();
            const heading = hash >= 0 ? left.slice(hash + 1).trim() : undefined;
            const link: MarkdownWikiLink = { target, heading, alias, isEmbed: embed };
            wikilinks.push(link);
            emit({ kind: "wikilink", link });
            i = close + 2;
            continue;
          }
        }
      }
      if (starts("[^", i, end)) {
        const close = find("]", i + 2, end);
        if (close !== null && close > i + 2) {
          const id = c.slice(i + 2, close).join("");
          if (!/\s/.test(id)) {
            emit({ kind: "footnoteReference", id });
            i = close + 1;
            continue;
          }
        }
      }
      const image = starts("![", i, end);
      if (image || ch === "[") {
        const open = image ? i + 1 : i;
        const close = bracketEnd(open, end, "[", "]");
        if (close !== null) {
          let destination: readonly [string, string | undefined] | undefined;
          let after = close + 1;
          if (after < end && c[after] === "(") {
            const paren = bracketEnd(after, end, "(", ")");
            if (paren !== null) {
              let body = c.slice(after + 1, paren).join("").trim();
              let title: string | undefined;
              const titleMatch = INLINE_LINK_TITLE.exec(body);
              if (titleMatch) {
                body = titleMatch[1];
                title = titleMatch[2];
              }
              if (body.startsWith("<") && body.endsWith(">")) body = body.slice(1, -1);
              destination = [body, title];
              after = paren + 1;
            }
          } else {
            let key = c.slice(open + 1, close).join("");
            if (after < end && c[after] === "[") {
              const second = find("]", after + 1, end);
              if (second !== null) {
                if (second > after + 1) key = c.slice(after + 1, second).join("");
                after = second + 1;
              }
            }
            destination = references[key.toLowerCase()];
          }
          if (destination) {
            const children = parseRange(open + 1, close, depth + 1);
            if (image) emit({ kind: "image", alt: inlinesPlainText(children), url: destination[0], title: destination[1] });
            else emit({ kind: "link", children, url: destination[0], title: destination[1] });
            i = after;
            continue;
          }
        }
      }
      if (ch === "<") {
        const close = find(">", i + 1, end);
        if (close !== null) {
          const body = c.slice(i + 1, close).join("");
          if (AUTOLINK.test(body)) {
            emit({ kind: "link", children: [{ kind: "text", value: body }], url: body });
            i = close + 1;
            continue;
          }
        }
      }
      if (ch === "*" || ch === "_" || ch === "~") {
        const len = run(i, end);
        const count = Math.min(len, ch === "~" ? 2 : 3);
        const after = i + len;
        const leftOk = after < end && !isWhitespace(c[after]);
        const intraword = ch === "_" && i > from && (isLetter(c[i - 1]) || isNumber(c[i - 1]));
        const close = leftOk && !intraword && len <= 3 && (ch !== "~" || count === 2) ? closer(ch, count, after, end) : null;
        if (close !== null) {
          const children = parseRange(after, close, depth + 1);
          if (ch === "~") emit({ kind: "strikethrough", children });
          else if (count === 3) emit({ kind: "strong", children: [{ kind: "emphasis", children }] });
          else if (count === 2) emit({ kind: "strong", children });
          else emit({ kind: "emphasis", children });
          i = close + count;
        } else {
          buf += c.slice(i, after).join("");
          i = after;
        }
        continue;
      }
      buf += ch;
      i += 1;
    }
    if (buf.length > 0) out.push({ kind: "text", value: buf });
    return out;
  };

  return parseRange(0, c.length, 0);
}
