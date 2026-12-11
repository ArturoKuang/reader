import { renderLatexMath } from "./latexMath";
import { highlightCode } from "./syntaxHighlighter";
import {
  escapeHtml,
  wikiLinkDisplayText,
  type MarkdownBlock,
  type MarkdownColumnAlignment,
  type MarkdownDocumentModel,
  type MarkdownFrontMatter,
  type MarkdownInline,
  type MarkdownWikiLink,
} from "./types";

/**
 * Offline HTML renderer ported from `Packages/ReaderCore/Sources/ReaderCore/MarkdownHTMLRenderer.swift`.
 * Never fetches remote resources or executes raw HTML from the Markdown source.
 */

export function isMermaidLanguage(language?: string): boolean {
  return (language ?? "").toLowerCase() === "mermaid";
}

function isSafeLink(url: string): boolean {
  const cleaned = url.replace(/[\s\u0000-\u001f]/g, "").toLowerCase();
  const colon = cleaned.indexOf(":");
  if (colon < 0) return true;
  const scheme = cleaned.slice(0, colon);
  if (/[\/#?]/.test(scheme)) return true;
  return ["http", "https", "mailto", "reader", "obsidian"].includes(scheme);
}

function renderFrontMatter(matter: MarkdownFrontMatter): string {
  if (matter.fields.length === 0) return "";
  const rows = matter.fields
    .map((field) => {
      const values =
        field.items.length === 0
          ? escapeHtml(field.value)
          : field.items.map((item) => `<span class="md-fm-chip">${escapeHtml(item)}</span>`).join("");
      return `<div class="md-fm-key">${escapeHtml(field.key)}</div><div class="md-fm-val">${values}</div>`;
    })
    .join("");
  return `<details class="md-frontmatter" data-md-exclude="true"><summary>Properties</summary><div class="md-fm-grid">${rows}</div></details>\n`;
}

export function renderMarkdownArticle(model: MarkdownDocumentModel): string {
  const cited: string[] = [];
  const citations: Record<string, number> = {};

  const renderWikiLink = (link: MarkdownWikiLink): string => {
    const label = escapeHtml(wikiLinkDisplayText(link));
    const classes = link.isEmbed ? "md-wikilink md-embed md-wikilink--unresolved" : "md-wikilink";
    if (link.target.length === 0 && link.heading) {
      const slug = link.heading.toLowerCase().trim().replace(/\s+/g, "-").replace(/[^\p{L}\p{N}_-]/gu, "");
      return `<a class="${classes}" href="#${escapeHtml(slug || "section")}">${label}</a>`;
    }
    return `<span class="${classes}" data-wikilink="${escapeHtml(link.target)}">${label}</span>`;
  };

  const renderImage = (url: string, alt: string, title?: string): string => {
    if (url.toLowerCase().startsWith("data:image/")) {
      const tip = title ? ` title="${escapeHtml(title)}"` : "";
      return `<img src="${escapeHtml(url)}" alt="${escapeHtml(alt)}"${tip}>`;
    }
    const label = escapeHtml(alt || url);
    if (isSafeLink(url) && url.includes(":")) {
      return `<a class="md-remote-image" href="${escapeHtml(url)}">${label}</a>`;
    }
    return `<span class="md-remote-image">${label}</span>`;
  };

  const renderInlines = (nodes: readonly MarkdownInline[]): string => {
    let html = "";
    for (const node of nodes) {
      switch (node.kind) {
        case "text":
          html += escapeHtml(node.value);
          break;
        case "emphasis":
          html += `<em>${renderInlines(node.children)}</em>`;
          break;
        case "strong":
          html += `<strong>${renderInlines(node.children)}</strong>`;
          break;
        case "strikethrough":
          html += `<del>${renderInlines(node.children)}</del>`;
          break;
        case "code":
          html += `<code>${escapeHtml(node.value)}</code>`;
          break;
        case "link": {
          const body = renderInlines(node.children);
          if (!isSafeLink(node.url)) {
            html += body;
          } else {
            const tip = node.title ? ` title="${escapeHtml(node.title)}"` : "";
            html += `<a href="${escapeHtml(node.url)}"${tip}>${body}</a>`;
          }
          break;
        }
        case "image":
          html += renderImage(node.url, node.alt, node.title);
          break;
        case "wikilink":
          html += renderWikiLink(node.link);
          break;
        case "math":
          html += renderLatexMath(node.tex, node.display).mathML;
          break;
        case "footnoteReference": {
          if (!(node.id in model.footnotes)) {
            html += escapeHtml(`[^${node.id}]`);
            break;
          }
          if (!cited.includes(node.id)) cited.push(node.id);
          const number = cited.indexOf(node.id) + 1;
          citations[node.id] = (citations[node.id] ?? 0) + 1;
          const suffix = citations[node.id] > 1 ? `-${citations[node.id]}` : "";
          html += `<a class="footnote-ref" id="fnref-${escapeHtml(node.id)}${suffix}" href="#fn-${escapeHtml(node.id)}" data-md-exclude="true">${number}</a>`;
          break;
        }
        case "softBreak":
          html += " ";
          break;
        case "lineBreak":
          html += "<br>\n";
          break;
      }
    }
    return html;
  };

  const renderRow = (cells: readonly MarkdownInline[][], tag: "th" | "td", alignments: readonly MarkdownColumnAlignment[]): string => {
    let html = "<tr>";
    for (let idx = 0; idx < cells.length; idx += 1) {
      const align = idx < alignments.length ? alignments[idx] : "none";
      const style = align === "none" ? "" : ` style="text-align: ${align}"`;
      html += `<${tag}${style}>${renderInlines(cells[idx])}</${tag}>`;
    }
    return `${html}</tr>`;
  };

  const renderBlock = (block: MarkdownBlock, tight: boolean): string => {
    switch (block.kind) {
      case "heading":
        return `<h${block.level} id="${escapeHtml(block.id)}">${renderInlines(block.content)}</h${block.level}>`;
      case "paragraph":
        return tight ? renderInlines(block.content) : `<p>${renderInlines(block.content)}</p>`;
      case "blockquote":
        return `<blockquote>\n${renderBlocks(block.blocks)}</blockquote>`;
      case "callout": {
        const head = renderInlines(block.title);
        const body = `<div class="callout-content">${renderBlocks(block.blocks)}</div>`;
        const attrs = `class="callout" data-callout="${escapeHtml(block.calloutType)}"`;
        if (block.fold === "fixed") return `<div ${attrs}><div class="callout-title">${head}</div>${body}</div>`;
        const open = block.fold === "expanded" ? " open" : "";
        return `<details ${attrs}${open}><summary class="callout-title">${head}</summary>${body}</details>`;
      }
      case "list": {
        const name = block.ordered ? "ol" : "ul";
        let attrs = block.ordered && block.start !== 1 ? ` start="${block.start}"` : "";
        if (block.items.some((item) => item.task !== undefined)) attrs += ' class="contains-task-list"';
        let html = `<${name}${attrs}>`;
        for (const item of block.items) {
          const body = renderBlocks(item.blocks, block.tight);
          if (item.task !== undefined) {
            html += `<li class="task-list-item${item.task ? " is-checked" : ""}"><input type="checkbox" disabled${item.task ? " checked" : ""}><div>${body}</div></li>`;
          } else {
            html += `<li>${body}</li>`;
          }
        }
        return `${html}</${name}>`;
      }
      case "table": {
        let html = `<div class="md-table-wrap"><table><thead>${renderRow(block.header, "th", block.alignments)}</thead><tbody>`;
        for (const row of block.rows) html += renderRow(row, "td", block.alignments);
        return `${html}</tbody></table></div>`;
      }
      case "code":
        if (isMermaidLanguage(block.language)) {
          return `<figure class="md-mermaid" data-mermaid="pending" data-md-exclude="true"><pre class="md-mermaid-source"><span class="md-code-lang" data-md-exclude="true">mermaid</span><code class="language-mermaid">${escapeHtml(block.text)}</code></pre></figure>`;
        }
        return `<pre>${block.language ? `<span class="md-code-lang" data-md-exclude="true">${escapeHtml(block.language)}</span>` : ""}<code>${highlightCode(block.text, block.language)}</code></pre>`;
      case "math":
        return renderLatexMath(block.tex, true).mathML;
      case "thematicBreak":
        return "<hr>";
    }
  };

  const renderBlocks = (blocks: readonly MarkdownBlock[], tight = false): string => {
    let html = "";
    for (const block of blocks) html += `${renderBlock(block, tight)}\n`;
    return html;
  };

  let html = model.frontMatter ? renderFrontMatter(model.frontMatter) : "";
  for (const section of model.sections) {
    html += `<section data-section-index="${section.index}" data-anchor="${escapeHtml(section.anchorID)}" data-section-title="${escapeHtml(section.title)}">\n${renderBlocks(section.blocks)}</section>\n`;
  }

  // Footnotes (cited first, then uncited sorted alphabetically)
  const order = [...cited];
  let items = "";
  let idx = 0;
  while (true) {
    if (idx === order.length) {
      const rest = Object.keys(model.footnotes)
        .filter((id) => !order.includes(id))
        .sort();
      if (rest.length === 0) break;
      order.push(...rest);
      for (const id of rest) {
        if (!cited.includes(id)) cited.push(id);
      }
    }
    const id = order[idx];
    const body = renderBlocks(model.footnotes[id] ?? []);
    for (const added of cited) {
      if (!order.includes(added)) order.push(added);
    }
    items += `<li id="fn-${escapeHtml(id)}">${body}<a class="footnote-backref" href="#fnref-${escapeHtml(id)}" data-md-exclude="true">↩</a></li>`;
    idx += 1;
  }
  if (items.length > 0) {
    html += `<section class="footnotes" data-md-exclude="true"><ol>${items}</ol></section>\n`;
  }
  return html;
}
