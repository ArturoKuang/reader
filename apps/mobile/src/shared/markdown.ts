import type { TocItem } from "../contract/types";

export interface RenderedMarkdown {
  html: string;
  toc: TocItem[];
  plainText: string;
}

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function slugify(text: string, seen: Map<string, number>): string {
  const base =
    text
      .toLowerCase()
      .replace(/[^\p{L}\p{N}\s-]/gu, "")
      .trim()
      .replace(/\s+/g, "-") || "section";
  const count = seen.get(base) ?? 0;
  seen.set(base, count + 1);
  return count === 0 ? `md-${base}` : `md-${base}-${count}`;
}

function sanitizeHref(raw: string): string {
  const trimmed = raw.trim();
  if (/^(https?:|mailto:|#)/i.test(trimmed)) return escapeHtml(trimmed);
  return "#";
}

function renderInline(raw: string): string {
  let out = "";
  let i = 0;
  while (i < raw.length) {
    // Inline code `...`
    if (raw[i] === "`") {
      const end = raw.indexOf("`", i + 1);
      if (end > i) {
        out += `<code>${escapeHtml(raw.slice(i + 1, end))}</code>`;
        i = end + 1;
        continue;
      }
    }
    // Inline math $...$
    if (raw[i] === "$" && raw[i + 1] !== "$" && raw[i + 1] !== " ") {
      const end = raw.indexOf("$", i + 1);
      if (end > i + 1 && raw[end - 1] !== " ") {
        out += `<span class="md-math-inline">${escapeHtml(raw.slice(i + 1, end))}</span>`;
        i = end + 1;
        continue;
      }
    }
    // Link [label](url)
    if (raw[i] === "[") {
      const closeBracket = raw.indexOf("]", i + 1);
      if (closeBracket > i && raw[closeBracket + 1] === "(") {
        const closeParen = raw.indexOf(")", closeBracket + 2);
        if (closeParen > closeBracket + 2) {
          const label = raw.slice(i + 1, closeBracket);
          const href = raw.slice(closeBracket + 2, closeParen);
          out += `<a href="${sanitizeHref(href)}" rel="noopener noreferrer">${renderInline(label)}</a>`;
          i = closeParen + 1;
          continue;
        }
      }
    }
    // WikiLink [[Target]] or [[Target|Alias]]
    if (raw[i] === "[" && raw[i + 1] === "[") {
      const closeWiki = raw.indexOf("]]", i + 2);
      if (closeWiki > i + 2) {
        const inner = raw.slice(i + 2, closeWiki);
        const parts = inner.split("|");
        const display = (parts[1] ?? parts[0] ?? "").trim();
        out += `<span class="md-wikilink">${escapeHtml(display)}</span>`;
        i = closeWiki + 2;
        continue;
      }
    }
    // Bold **...** or __...__
    if ((raw[i] === "*" && raw[i + 1] === "*") || (raw[i] === "_" && raw[i + 1] === "_")) {
      const delim = raw.slice(i, i + 2);
      const end = raw.indexOf(delim, i + 2);
      if (end > i + 2) {
        out += `<strong>${renderInline(raw.slice(i + 2, end))}</strong>`;
        i = end + 2;
        continue;
      }
    }
    // Strikethrough ~~...~~
    if (raw[i] === "~" && raw[i + 1] === "~") {
      const end = raw.indexOf("~~", i + 2);
      if (end > i + 2) {
        out += `<del>${renderInline(raw.slice(i + 2, end))}</del>`;
        i = end + 2;
        continue;
      }
    }
    // Italic *...* or _..._
    if ((raw[i] === "*" || raw[i] === "_") && raw[i + 1] !== " ") {
      const delim = raw[i]!;
      const end = raw.indexOf(delim, i + 1);
      if (end > i + 1 && raw[end - 1] !== " ") {
        out += `<em>${renderInline(raw.slice(i + 1, end))}</em>`;
        i = end + 1;
        continue;
      }
    }
    out += escapeHtml(raw[i]!);
    i += 1;
  }
  return out;
}

function splitTableRow(line: string): string[] {
  const trimmed = line.trim().replace(/^\|/, "").replace(/\|$/, "");
  return trimmed.split("|").map((cell) => cell.trim());
}

function isTableSeparator(line: string): boolean {
  const trimmed = line.trim();
  return /^\|?[\s:-]+\|[\s|:-]*$/.test(trimmed);
}

/**
 * Offline, XSS-safe Markdown renderer matching Reader macOS's Markdown support:
 * headings with TOC extraction, GFM tables, task lists, blockquotes, fenced code,
 * display/inline math, wikilinks, and Mermaid diagram blocks (with Source toggle,
 * skipped by Find/TTS/highlights via data-md-skip).
 */
export function renderMarkdownDocument(source: string): RenderedMarkdown {
  const normalized = source.replace(/\r\n?/g, "\n");
  // Strip optional YAML front matter
  let body = normalized;
  if (body.startsWith("---\n")) {
    const close = body.indexOf("\n---\n", 4);
    if (close > 0) body = body.slice(close + 5);
  }

  const lines = body.split("\n");
  const toc: TocItem[] = [];
  const seenSlugs = new Map<string, number>();
  const htmlBlocks: string[] = [];
  const plainParts: string[] = [];

  let i = 0;
  while (i < lines.length) {
    const line = lines[i]!;
    if (!line.trim()) {
      i += 1;
      continue;
    }

    // Fenced code or Mermaid block
    const fenceMatch = /^(`{3,}|~{3,})\s*([^\s]*)/.exec(line.trim());
    if (fenceMatch) {
      const fence = fenceMatch[1]!;
      const lang = (fenceMatch[2] ?? "").toLowerCase();
      const codeLines: string[] = [];
      i += 1;
      while (i < lines.length && !lines[i]!.trim().startsWith(fence)) {
        codeLines.push(lines[i]!);
        i += 1;
      }
      if (i < lines.length) i += 1;
      const codeText = codeLines.join("\n");
      if (lang === "mermaid") {
        htmlBlocks.push(
          `<figure class="md-mermaid" data-md-skip="true">` +
            `<figcaption class="md-mermaid-head"><span>Mermaid diagram</span><button type="button" class="md-mermaid-toggle" data-toggle-source="1">Source</button></figcaption>` +
            `<pre class="md-mermaid-preview">${escapeHtml(codeText)}</pre>` +
            `<pre class="md-mermaid-source" hidden>${escapeHtml(codeText)}</pre>` +
            `</figure>`,
        );
      } else {
        const badge = lang ? `<div class="md-code-lang">${escapeHtml(lang)}</div>` : "";
        htmlBlocks.push(`<div class="md-code-block">${badge}<pre><code>${escapeHtml(codeText)}</code></pre></div>`);
        plainParts.push(codeText);
      }
      continue;
    }

    // Display math block $$...$$
    if (line.trim().startsWith("$$")) {
      const mathLines: string[] = [];
      const rest = line.trim().slice(2);
      if (rest.endsWith("$$") && rest.length > 2) {
        mathLines.push(rest.slice(0, -2));
        i += 1;
      } else {
        if (rest) mathLines.push(rest);
        i += 1;
        while (i < lines.length && !lines[i]!.trim().endsWith("$$")) {
          mathLines.push(lines[i]!);
          i += 1;
        }
        if (i < lines.length) {
          const endLine = lines[i]!.trim().replace(/\$\$$/, "");
          if (endLine) mathLines.push(endLine);
          i += 1;
        }
      }
      const mathText = mathLines.join("\n").trim();
      htmlBlocks.push(`<div class="md-math-block">${escapeHtml(mathText)}</div>`);
      plainParts.push(mathText);
      continue;
    }

    // Horizontal rule
    if (/^\s*(?:-\s*){3,}$|^\s*(?:\*\s*){3,}$|^\s*(?:_\s*){3,}$/.test(line)) {
      htmlBlocks.push("<hr />");
      i += 1;
      continue;
    }

    // Heading
    const headingMatch = /^(#{1,6})\s+(.+?)\s*#*$/.exec(line);
    if (headingMatch) {
      const level = headingMatch[1]!.length;
      const text = headingMatch[2]!.trim();
      const anchorId = slugify(text, seenSlugs);
      toc.push({ id: anchorId, label: text.replace(/[*_`~]/g, ""), level, anchorId });
      htmlBlocks.push(`<h${level} id="${anchorId}">${renderInline(text)}</h${level}>`);
      plainParts.push(text);
      i += 1;
      continue;
    }

    // GFM Table
    if (line.includes("|") && i + 1 < lines.length && isTableSeparator(lines[i + 1]!)) {
      const headers = splitTableRow(line);
      i += 2;
      const rows: string[][] = [];
      while (i < lines.length && lines[i]!.trim() && lines[i]!.includes("|")) {
        rows.push(splitTableRow(lines[i]!));
        i += 1;
      }
      const headHtml = headers.map((cell) => `<th>${renderInline(cell)}</th>`).join("");
      const bodyHtml = rows
        .map((row) => `<tr>${headers.map((_, idx) => `<td>${renderInline(row[idx] ?? "")}</td>`).join("")}</tr>`)
        .join("");
      htmlBlocks.push(`<div class="md-table-wrap"><table><thead><tr>${headHtml}</tr></thead><tbody>${bodyHtml}</tbody></table></div>`);
      plainParts.push(headers.join(" "), ...rows.map((r) => r.join(" ")));
      continue;
    }

    // Blockquote
    if (line.trim().startsWith(">")) {
      const quoteLines: string[] = [];
      while (i < lines.length && lines[i]!.trim().startsWith(">")) {
        quoteLines.push(lines[i]!.replace(/^\s*>\s?/, ""));
        i += 1;
      }
      const joined = quoteLines.join("\n").trim();
      htmlBlocks.push(`<blockquote><p>${renderInline(joined).replace(/\n/g, "<br />")}</p></blockquote>`);
      plainParts.push(joined);
      continue;
    }

    // Unordered / Task List
    if (/^\s*[-*+]\s+/.test(line)) {
      const items: string[] = [];
      while (i < lines.length && /^\s*[-*+]\s+/.test(lines[i]!)) {
        const content = lines[i]!.replace(/^\s*[-*+]\s+/, "");
        const task = /^\[( |x|X)\]\s+(.*)$/.exec(content);
        if (task) {
          const checked = task[1]!.toLowerCase() === "x";
          items.push(
            `<li class="md-task"><input type="checkbox" disabled ${checked ? "checked" : ""} /> <span>${renderInline(task[2]!)}</span></li>`,
          );
          plainParts.push(task[2]!);
        } else {
          items.push(`<li>${renderInline(content)}</li>`);
          plainParts.push(content);
        }
        i += 1;
      }
      htmlBlocks.push(`<ul>${items.join("")}</ul>`);
      continue;
    }

    // Ordered List
    if (/^\s*\d+\.\s+/.test(line)) {
      const items: string[] = [];
      while (i < lines.length && /^\s*\d+\.\s+/.test(lines[i]!)) {
        const content = lines[i]!.replace(/^\s*\d+\.\s+/, "");
        items.push(`<li>${renderInline(content)}</li>`);
        plainParts.push(content);
        i += 1;
      }
      htmlBlocks.push(`<ol>${items.join("")}</ol>`);
      continue;
    }

    // Paragraph
    const paraLines: string[] = [];
    while (
      i < lines.length &&
      lines[i]!.trim() &&
      !/^(#{1,6}\s+|```|~~~|\$\$|>|\s*[-*+]\s+|\s*\d+\.\s+)/.test(lines[i]!)
    ) {
      paraLines.push(lines[i]!.trim());
      i += 1;
    }
    const text = paraLines.join(" ");
    htmlBlocks.push(`<p>${renderInline(text)}</p>`);
    plainParts.push(text);
  }

  return {
    html: htmlBlocks.join("\n"),
    toc,
    plainText: plainParts.join("\n\n"),
  };
}
