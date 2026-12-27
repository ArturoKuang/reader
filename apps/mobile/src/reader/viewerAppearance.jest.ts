/** @jest-environment jsdom */
import { describe, expect, it, jest } from "@jest/globals";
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

describe("moving on through a page", () => {
  it("is something a finger does, once for each touch, and never a page that moves by itself", () => {
    const html = pdfViewerHtml();
    const source = html.slice(html.indexOf("let draggedFrom"), html.indexOf("const COVER_WIDTH"));
    const emit = jest.fn();
    const page = { scrollY: 0, addEventListener: (type: string, run: () => void) => window.addEventListener(`page-${type}`, run) };
    new Function("window", "emit", source)(page, emit);
    const scroll = (to: number) => { page.scrollY = to; window.dispatchEvent(new Event("page-scroll")); };
    const touch = (type: string) => document.dispatchEvent(new Event(type));
    scroll(400);
    touch("touchstart");
    touch("touchend");
    scroll(800);
    expect(emit).not.toHaveBeenCalled();
    touch("touchstart");
    touch("touchmove");
    scroll(815);
    expect(emit).not.toHaveBeenCalled();
    scroll(830);
    touch("touchmove");
    scroll(900);
    expect(emit).toHaveBeenCalledTimes(1);
    expect(emit).toHaveBeenCalledWith({ type: "moved" });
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
