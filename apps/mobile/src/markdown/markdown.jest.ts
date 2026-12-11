import { describe, expect, it } from "@jest/globals";
import { highlightCode, parseMarkdown, renderLatexMath, renderMarkdownArticle } from "./index";
import { markdownViewerHtml } from "../reader/viewerHtml";

describe("offline Markdown parser & renderer", () => {
  it("parses YAML frontmatter, headings, duplicate slugs, and sections matching ReaderCore", () => {
    const source = [
      "---",
      "title: Field Notes",
      "tags: [swift, mobile]",
      "author: Arturo",
      "---",
      "Intro paragraph before headings.",
      "",
      "# Overview",
      "First overview body.",
      "",
      "## Overview",
      "Second overview body.",
    ].join("\n");

    const model = parseMarkdown(source, "notes.md");
    expect(model.title).toBe("Field Notes");
    expect(model.frontMatter?.tags).toEqual(["swift", "mobile"]);
    expect(model.headings.map((h) => ({ id: h.id, level: h.level, sectionIndex: h.sectionIndex }))).toEqual([
      { id: "overview", level: 1, sectionIndex: 1 },
      { id: "overview-1", level: 2, sectionIndex: 2 },
    ]);
    expect(model.sections.map((s) => ({ index: s.index, anchorID: s.anchorID, title: s.title }))).toEqual([
      { index: 0, anchorID: "md-preamble", title: "Field Notes" },
      { index: 1, anchorID: "overview", title: "Overview" },
      { index: 2, anchorID: "overview-1", title: "Overview" },
    ]);

    const html = renderMarkdownArticle(model);
    expect(html).toContain('<details class="md-frontmatter" data-md-exclude="true">');
    expect(html).toContain('<span class="md-fm-chip">swift</span>');
    expect(html).toContain('<section data-section-index="0" data-anchor="md-preamble" data-section-title="Field Notes">');
    expect(html).toContain('<section data-section-index="1" data-anchor="overview" data-section-title="Overview">');
    expect(html).toContain('<h2 id="overview-1">Overview</h2>');
  });

  it("renders GFM tables with alignments, task lists, Obsidian callouts, wikilinks, and footnotes", () => {
    const source = [
      "# Spec",
      "",
      "| Feature | Status | Score |",
      "| :--- | :---: | ---: |",
      "| Tables | Done | 100 |",
      "",
      "- [x] Ship Markdown",
      "- [ ] Celebrate",
      "",
      "> [!warning]- Watch out",
      "> Mind the **gap** and [[Architecture#Sync|sync design]].",
      "",
      "Claim with citation[^1].",
      "",
      "[^1]: Primary source note.",
    ].join("\n");

    const model = parseMarkdown(source, "spec.md");
    const html = renderMarkdownArticle(model);

    expect(html).toContain('<th style="text-align: left">Feature</th>');
    expect(html).toContain('<th style="text-align: center">Status</th>');
    expect(html).toContain('<th style="text-align: right">Score</th>');
    expect(html).toContain('<ul class="contains-task-list">');
    expect(html).toContain('<li class="task-list-item is-checked"><input type="checkbox" disabled checked>');
    expect(html).toContain('<details class="callout" data-callout="warning"><summary class="callout-title">Watch out</summary>');
    expect(html).toContain('<span class="md-wikilink" data-wikilink="Architecture">sync design</span>');
    expect(html).toContain('<a class="footnote-ref" id="fnref-1" href="#fn-1" data-md-exclude="true">1</a>');
    expect(html).toContain('<section class="footnotes" data-md-exclude="true"><ol><li id="fn-1">');
  });

  it("renders inline and display LaTeX math as native MathML", () => {
    const inline = renderLatexMath("\\alpha + \\frac{1}{2} x^2", false);
    expect(inline.mathML).toContain('xmlns="http://www.w3.org/1998/Math/MathML"');
    expect(inline.mathML).toContain('display="inline"');
    expect(inline.mathML).toContain("<mi>α</mi>");
    expect(inline.mathML).toContain("<mfrac>");
    expect(inline.mathML).toContain("<msup>");

    const model = parseMarkdown("$$\n\\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}\n$$", "math.md");
    const html = renderMarkdownArticle(model);
    expect(html).toContain('display="block"');
    expect(html).toContain("<munderover>");
  });

  it("highlights fenced code blocks and renders mermaid blocks as offline pending figures", () => {
    const swift = highlightCode('let x = "hi" // comment', "swift");
    expect(swift).toContain('<span class="tok-kw">let</span>');
    expect(swift).toContain('<span class="tok-str">&quot;hi&quot;</span>');
    expect(swift).toContain('<span class="tok-com">// comment</span>');

    const source = [
      "```ts",
      "const count: number = 42;",
      "```",
      "",
      "```MERMAID",
      "graph LR",
      "  A[Mac] --> B[Phone]",
      "```",
    ].join("\n");
    const html = renderMarkdownArticle(parseMarkdown(source, "arch.md"));
    expect(html).toContain('<span class="md-code-lang" data-md-exclude="true">ts</span>');
    expect(html).toContain('<span class="tok-kw">const</span>');
    expect(html).toContain('<figure class="md-mermaid" data-mermaid="pending" data-md-exclude="true">');
    expect(html).toContain('<code class="language-mermaid">graph LR\n  A[Mac] --&gt; B[Phone]</code>');
  });

  it("keeps raw HTML literal, blocks unsafe link schemes, and never emits remote <img> tags", () => {
    const source = [
      "<script>alert(1)</script>",
      "[click](javascript:alert(2))",
      "![diagram](https://example.com/pic.png)",
      "![inline](data:image/png;base64,AAAA)",
    ].join("\n\n");
    const html = renderMarkdownArticle(parseMarkdown(source, "safe.md"));
    expect(html).toContain("&lt;script&gt;alert(1)&lt;/script&gt;");
    expect(html).not.toContain("<script>");
    expect(html).not.toContain("javascript:");
    expect(html).not.toContain('<img src="https://example.com/pic.png"');
    expect(html).toContain('<a class="md-remote-image" href="https://example.com/pic.png">diagram</a>');
    expect(html).toContain('<img src="data:image/png;base64,AAAA" alt="inline">');
  });

  it("ships markdownViewerHtml with strict CSP, offline Mermaid loader, and restore re-anchor tagging", () => {
    const html = markdownViewerHtml();
    expect(html).toContain("default-src 'none'");
    expect(html).toContain("./mermaid/mermaid.min.js");
    expect(html).toContain('securityLevel: "strict"');
    expect(html).toContain('reason: "restore"');
    expect(html).toContain("escapeAttrValue");
  });
});
