/** @jest-environment jsdom */
import { describe, expect, it } from "@jest/globals";
import { epubViewerHtml, markdownViewerHtml, pdfViewerHtml } from "./viewerHtml";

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
