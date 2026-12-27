/** @jest-environment jsdom */
import { describe, expect, it } from "@jest/globals";
import { epubViewerHtml, markdownViewerHtml, pdfViewerHtml } from "./viewerHtml";

describe("the paragraphs of a chapter", () => {
  it("finds where each one starts in text that runs them together", () => {
    const html = epubViewerHtml();
    const source = html.slice(html.indexOf("function blockStarts("), html.indexOf("async function sectionDocs("));
    const blockStarts = new Function("root", "NodeFilter", `${source}; return blockStarts(root);`);
    const body = document.createElement("div");
    body.innerHTML = "\n<h1>Loomings</h1><p>Call me <i>Ishmael</i>.\nSome years ago</p> <p>It is<br>a way</p>";
    const text = body.textContent;
    const starts: number[] = blockStarts(body, NodeFilter);
    expect(starts.map((start, index) => text.slice(start, starts[index + 1]).trim())).toEqual([
      "Loomings", "Call me Ishmael.\nSome years ago", "It is", "a way",
    ]);
  });
});

describe("viewer backgrounds before the appearance message", () => {
  it.each([
    { format: "PDF", build: pdfViewerHtml },
    { format: "EPUB", build: epubViewerHtml },
    { format: "Markdown and HTML", build: markdownViewerHtml },
  ])("$format leaves the native reading surface visible", ({ format, build }) => {
    // Inspect the initial markup without running the bridge or loading book data.
    document.documentElement.innerHTML = build();
    if (format === "EPUB") document.body.append(document.createElement("foliate-view"));
    for (const element of document.querySelectorAll("html, body, foliate-view, #pages, #article-wrap")) {
      expect(getComputedStyle(element).backgroundColor).toBe("rgba(0, 0, 0, 0)");
    }
  });
});
