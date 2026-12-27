import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { parseViewerMessage } from "./bridge";
import { epubViewerHtml, markdownViewerHtml, pdfViewerHtml } from "./viewerHtml";
import { looseSpan } from "../viewer";
import { locate } from "../highlight/locate";
import { emptyShelf, parseShelf, serializeShelf } from "../shared/shelf";
import { addHighlight, reanchorRecords } from "../highlight/store";
import type { HighlightRecord } from "../contract/types";

describe("viewer bridge", () => {
  test("accepts viewer messages and rejects anything else", () => {
    const selection = { type: "selection", id: "s1", quote: "Ishmael", before: "Call me ", after: ".", sentence: "Call me Ishmael.", rects: [] };
    expect(parseViewerMessage(JSON.stringify(selection))).toMatchObject(selection);
    expect(parseViewerMessage(JSON.stringify({ ...selection, id: undefined }))).toBeNull();
    const action = { type: "help-action", id: "s1", act: "send", value: "Why?" };
    expect(parseViewerMessage(JSON.stringify(action))).toEqual(action);
    expect(parseViewerMessage(JSON.stringify({ type: "help-action", id: "s1" }))).toBeNull();
    const draft = { type: "help-draft", id: "s1", question: "", words: "It needs water." };
    expect(parseViewerMessage(JSON.stringify(draft))).toEqual(draft);
    expect(parseViewerMessage(JSON.stringify({ ...draft, words: 4 }))).toBeNull();
    expect(parseViewerMessage(JSON.stringify({ type: "open-pdf" }))).toBeNull();
    expect(parseViewerMessage(JSON.stringify({ type: "location", format: "pdf" }))).toBeNull();
    expect(parseViewerMessage(JSON.stringify({ type: "location", format: "pdf", page: 4, pageCount: 10 }))).toEqual({
      type: "location",
      format: "pdf",
      page: 4,
      pageCount: 10,
    });
    expect(
      parseViewerMessage(JSON.stringify({ type: "located", id: "h1", found: false, page: 3, prefix: "", suffix: "", rects: [] })),
    ).toBeNull();
    expect(
      parseViewerMessage(JSON.stringify({ type: "located", id: "h1", found: false, prefix: "", suffix: "", rects: [] })),
    ).toMatchObject({ type: "located", id: "h1", found: false });
    expect(parseViewerMessage(JSON.stringify({ type: "ready", format: "markdown" }))).toEqual({
      type: "ready",
      format: "markdown",
    });
    expect(
      parseViewerMessage(
        JSON.stringify({ type: "location", format: "markdown", anchor: "mdloc(s=1,a=intro)", section: "Intro", progression: 0.25 }),
      ),
    ).toEqual({
      type: "location",
      format: "markdown",
      anchor: "mdloc(s=1,a=intro)",
      section: "Intro",
      progression: 0.25,
    });
  });
});

describe("re-anchor when the hint is wrong", () => {
  const quote = "driving off the spleen";
  const prefix = "way I have of ";
  const suffix = ".";

  test("a PDF page hint of 99 is replaced by the page that contains the quote", () => {
    const created = addHighlight(
      [],
      { quote, prefix, suffix, page: 99, rects: [[1, 2, 3, 4]] },
      1,
      "h1",
    );
    const moved = reanchorRecords(created.highlights, [], [
      { page: 1, section: "Page 1", text: "Call me Ishmael." },
      { page: 2, section: "Page 2", text: "It is a way I have of driving off the spleen." },
    ]);
    expect(moved.unresolvedIDs).toEqual([]);
    expect(moved.highlights[0]?.page).toBe(2);
    expect(moved.highlights[0]?.section).toBe("Page 2");
  });

  test("a bogus EPUB CFI is replaced from the quote", () => {
    const highlight: HighlightRecord = {
      id: "h-epub",
      color: 1,
      quote,
      prefix,
      suffix,
      cfi: "epubcfi(/6/98!/4,/1:0,/1:1)",
      rects: [],
      extras: {},
    };
    const moved = reanchorRecords([highlight], [], [
      { spineIndex: 0, section: "Chapter 1", text: "Call me Ishmael." },
      { spineIndex: 1, section: "Chapter 2", text: "It is a way I have of driving off the spleen." },
    ]);
    expect(moved.highlights[0]?.cfi?.startsWith("epubcfi(/6/4!")).toBe(true);
    expect(moved.highlights[0]?.cfi).not.toBe(highlight.cfi);
  });

  test("a stale Markdown mdloc hint is replaced from the quote", () => {
    const highlight: HighlightRecord = {
      id: "h-md",
      color: 1,
      quote,
      prefix,
      suffix,
      cfi: "mdloc(s=99,a=missing,o=0,e=1)",
      rects: [],
      extras: {},
    };
    const moved = reanchorRecords([highlight], [], [
      { markdownSection: 0, anchorID: "intro", section: "Intro", text: "Call me Ishmael." },
      { markdownSection: 1, anchorID: "spleen", section: "Spleen", text: "It is a way I have of driving off the spleen." },
    ]);
    expect(moved.unresolvedIDs).toEqual([]);
    expect(moved.highlights[0]?.cfi).toBe("mdloc(s=1,a=spleen,o=22,e=44)");
    expect(moved.highlights[0]?.section).toBe("Spleen");
  });
});

describe("local shelf", () => {
  test("round-trips highlights separately from notes and keeps color 1 as the default", () => {
    const fresh = parseShelf(null);
    expect(fresh.lastColor).toBe(1);
    const saved = serializeShelf({
      ...emptyShelf(),
      lastColor: 4,
      highlights: [
        {
          id: "h1",
          color: 4,
          quote: "Ishmael",
          prefix: "Call me ",
          suffix: ".",
          page: 1,
          rects: [[72, 680, 160, 700]],
          extras: {},
        },
      ],
      notes: [
        {
          id: "h1",
          quote: "Ishmael",
          prefix: "Call me ",
          suffix: ".",
          page: 1,
          ai: false,
          scope: "passage",
          body: "The narrator.",
          extras: {},
        },
      ],
    });
    const loaded = parseShelf(saved);
    expect(loaded.highlights[0]?.id).toBe("h1");
    expect(loaded.notes[0]?.id).toBe("h1");
    expect("noteId" in (loaded.highlights[0] ?? {})).toBe(false);
    expect(loaded.notes[0]?.body).toBe("The narrator.");
    expect("body" in (loaded.highlights[0] ?? {})).toBe(false);
  });
});

describe("sample books", () => {
  test("the PDF contains extractable text and the EPUB contains both chapters", () => {
    const dir = join(__dirname, "../../assets/samples");
    const pdf = readFileSync(join(dir, "ishmael-pdf.pdf"));
    const epub = readFileSync(join(dir, "ishmael-epub.epub"));
    expect(pdf.subarray(0, 5).toString()).toBe("%PDF-");
    expect(pdf.toString("latin1")).toContain("Call me Ishmael.");
    expect(pdf.toString("latin1")).toContain("/ID [<4B1E77C0>");
    expect(epub.subarray(0, 2).toString()).toBe("PK");
    expect(epub.toString("latin1")).toContain("chapter1.xhtml");
    expect(epub.toString("latin1")).toContain("driving off the spleen");
    const catalog = JSON.parse(readFileSync(join(dir, "catalog.json"), "utf8")) as {
      pdf: { fingerprint: string };
      epub: { fingerprint: string };
    };
    expect(catalog.pdf.fingerprint).toBe(`sha256:${createHash("sha256").update(pdf).digest("hex")}`);
    expect(catalog.epub.fingerprint).toBe(`sha256:${createHash("sha256").update(epub).digest("hex")}`);
  });
});

describe("epub viewer HTML", () => {
  test("the CFI spine regex is valid after template-literal escaping", () => {
    const html = epubViewerHtml();
    expect(html).toContain(String.raw`/epubcfi\(\/6\/(\d+)/`);
    expect(html).not.toContain("/epubcfi(/6/(d+)/");
  });

  test("the PDF viewer tags restore re-anchors with reason restore", () => {
    const html = pdfViewerHtml();
    expect(html).toContain('reason: "restore"');
    expect(html).toContain("escapeAttrValue");
  });

  test("findQuoteSpan trims whitespace in parity with highlight/locate without overshooting", () => {
    for (const html of [pdfViewerHtml(), epubViewerHtml(), markdownViewerHtml()]) {
      const startMarker = "function findQuoteOccurrences(";
      const endMarker = "const NOTE_LINE";
      const from = html.indexOf(startMarker);
      const to = html.indexOf(endMarker);
      expect(from).toBeGreaterThan(-1);
      expect(to).toBeGreaterThan(from);
      const fn = new Function("ReaderHelp", `${html.slice(from, to)}; return { findQuote, findQuoteSpan };`) as (help: { looseSpan: typeof looseSpan }) => {
        findQuote: (text: string, quote: string, prefix: string, suffix: string) => number | null;
        findQuoteSpan: (
          text: string,
          quote: string,
          prefix: string,
          suffix: string,
        ) => { start: number; end: number; needle: string } | null;
      };
      const { findQuoteSpan } = fn({ looseSpan });
      const text = "Call me Ishmael.";
      const paddedQuote = "  Ishmael  ";
      const expected = locate(paddedQuote, "Call me ", ".", [{ page: 1, text }]);
      const actual = findQuoteSpan(text, paddedQuote, "Call me ", ".");
      expect(expected).not.toBeNull();
      expect(actual).toEqual({ start: expected!.start, end: expected!.end, needle: "Ishmael" });
      expect(actual!.end).toBeLessThanOrEqual(text.length);
      expect(text.slice(actual!.start, actual!.end)).toBe("Ishmael");
      expect(findQuoteSpan(text, "   ", "", "")).toBeNull();
      // The Mac keeps a PDF's line breaks. This page has none.
      expect(findQuoteSpan("a check. a strong check, a check", "a\ncheck", "strong check, ", "")).toMatchObject({ start: 25, end: 32 });
      expect(findQuoteSpan("One\nway.” Another way.", "One way.”", "", " then")).toMatchObject({ needle: "One\nway.”" });
      expect(html).not.toContain("index + highlight.quote.length");
      expect(html).not.toContain("index + request.quote.length");
    }
  });
});
