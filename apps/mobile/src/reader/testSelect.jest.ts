import { readFileSync } from "node:fs";
import { join } from "node:path";
import { afterEach, describe, expect, test } from "@jest/globals";
import { parseHostMessage, parseViewerMessage } from "./bridge";
import {
  clearViewerPerfMarks,
  formatViewerPerfLogLine,
  recentViewerPerfMarks,
  recordViewerPerfMark,
} from "./perfMarks";
import { buildTestSelectUrl, isPairingDeepLink, parseTestSelectUrl } from "./testSelect";
import { epubViewerHtml, pdfViewerHtml } from "./viewerHtml";

describe("debug-only by-quote selection deep link (spec §7.7)", () => {
  const originalDev = (globalThis as { __DEV__?: boolean }).__DEV__;

  afterEach(() => {
    (globalThis as { __DEV__?: boolean }).__DEV__ = originalDev;
    clearViewerPerfMarks();
  });

  test("parses quote, occurrence, prefix, and suffix in __DEV__ builds", () => {
    (globalThis as { __DEV__?: boolean }).__DEV__ = true;

    expect(parseTestSelectUrl("readersync://test/select?quote=Ishmael")).toEqual({
      quote: "Ishmael",
      occurrence: 1,
      prefix: "",
      suffix: "",
    });

    const url = buildTestSelectUrl({
      quote: "brown fox",
      occurrence: 2,
      prefix: "The quick ",
      suffix: " jumps",
    });
    expect(url).toContain("readersync://test/select?");
    expect(parseTestSelectUrl(url)).toEqual({
      quote: "brown fox",
      occurrence: 2,
      prefix: "The quick ",
      suffix: " jumps",
    });
  });

  test("release builds (!__DEV__) completely reject and ignore readersync://test/select", () => {
    const url = "readersync://test/select?quote=Ishmael&occurrence=1";
    expect(parseTestSelectUrl(url, { isDev: false })).toBeNull();

    (globalThis as { __DEV__?: boolean }).__DEV__ = false;
    expect(parseTestSelectUrl(url)).toBeNull();
  });

  test("rejects malformed URLs, missing quotes, invalid occurrences, and non-select routes", () => {
    expect(parseTestSelectUrl("not a url", { isDev: true })).toBeNull();
    expect(parseTestSelectUrl("https://test/select?quote=Ishmael", { isDev: true })).toBeNull();
    expect(parseTestSelectUrl("readersync://pair?v=2&url=http://127.0.0.1:8789/v1/reader&token=t&server=s", { isDev: true })).toBeNull();
    expect(parseTestSelectUrl("readersync://test/other?quote=Ishmael", { isDev: true })).toBeNull();
    expect(parseTestSelectUrl("readersync://test/select?quote=", { isDev: true })).toBeNull();
    expect(parseTestSelectUrl("readersync://test/select?quote=%20%20", { isDev: true })).toBeNull();
    expect(parseTestSelectUrl("readersync://test/select?quote=Ishmael&occurrence=0", { isDev: true })).toBeNull();
    expect(parseTestSelectUrl("readersync://test/select?quote=Ishmael&occurrence=-2", { isDev: true })).toBeNull();
    expect(parseTestSelectUrl("readersync://test/select?quote=Ishmael&occurrence=abc", { isDev: true })).toBeNull();
  });

  test("isPairingDeepLink accepts only readersync://pair and ignores readersync://test/select", () => {
    expect(
      isPairingDeepLink("readersync://pair?v=2&url=http://127.0.0.1:8789/v1/reader&token=t&server=s"),
    ).toBe(true);
    expect(isPairingDeepLink("readersync://test/select?quote=Ishmael&occurrence=1")).toBe(false);
    expect(isPairingDeepLink("https://example.com/pair")).toBe(false);
    expect(isPairingDeepLink("not-a-url")).toBe(false);
  });
});

describe("viewer bridge strict typing for select-quote and perf marks", () => {
  test("validates select-quote host messages and rejects illegal payloads", () => {
    expect(
      parseHostMessage(
        JSON.stringify({
          type: "select-quote",
          quote: "brown fox",
          occurrence: 2,
          prefix: "The quick ",
          suffix: " jumps",
        }),
      ),
    ).toEqual({
      type: "select-quote",
      quote: "brown fox",
      occurrence: 2,
      prefix: "The quick ",
      suffix: " jumps",
    });

    expect(parseHostMessage(JSON.stringify({ type: "select-quote", quote: "   " }))).toBeNull();
    expect(parseHostMessage(JSON.stringify({ type: "select-quote", quote: "fox", occurrence: 0 }))).toBeNull();
    expect(parseHostMessage(JSON.stringify({ type: "select-quote", quote: "fox", occurrence: 1.5 }))).toBeNull();
    expect(parseHostMessage(JSON.stringify({ type: "select-quote", quote: "fox", prefix: 42 }))).toBeNull();
  });

  test("validates open-to-first-render perf viewer messages and rejects malformed marks", () => {
    expect(
      parseViewerMessage(
        JSON.stringify({
          type: "perf",
          mark: "open-to-first-render",
          format: "pdf",
          durationMs: 42.5,
          pageCount: 10,
        }),
      ),
    ).toEqual({
      type: "perf",
      mark: "open-to-first-render",
      format: "pdf",
      durationMs: 42.5,
      pageCount: 10,
      sectionCount: undefined,
    });

    expect(
      parseViewerMessage(
        JSON.stringify({
          type: "perf",
          mark: "unknown-mark",
          format: "pdf",
          durationMs: 12,
        }),
      ),
    ).toBeNull();
    expect(
      parseViewerMessage(
        JSON.stringify({
          type: "perf",
          mark: "open-to-first-render",
          format: "pdf",
          durationMs: -1,
        }),
      ),
    ).toBeNull();
  });

  test("PDF and EPUB viewer HTML wire select-quote and performance.now open-to-first-render marks", () => {
    const pdf = pdfViewerHtml();
    const epub = epubViewerHtml();
    for (const html of [pdf, epub]) {
      expect(html).toContain("findQuoteOccurrences");
      expect(html).toContain('message.type === "select-quote"');
      expect(html).toContain("performance.now");
      expect(html).toContain('"open-to-first-render"');
    }
    expect(pdf).toContain("selectQuotePdf");
    expect(epub).toContain("selectQuoteEpub");
  });

  test("viewer perf ring buffer caps entries and formats structured [reader-perf] lines", () => {
    (globalThis as { __DEV__?: boolean }).__DEV__ = false;
    for (let i = 0; i < 125; i += 1) {
      recordViewerPerfMark({
        mark: "open-to-first-render",
        format: "pdf",
        bookId: `book-${i}`,
        durationMs: i,
        pageCount: 10,
        recordedAt: "2026-11-28T00:00:00.000Z",
      });
    }
    expect(recentViewerPerfMarks()).toHaveLength(100);
    const latest = recentViewerPerfMarks()[99];
    expect(latest?.bookId).toBe("book-124");
    expect(formatViewerPerfLogLine(latest!)).toContain("[reader-perf]");
  });
});

describe("mobile platform scope (spec §14 Q2)", () => {
  test("app.json excludes web from supported platforms", () => {
    const appJson = JSON.parse(readFileSync(join(__dirname, "../../app.json"), "utf8")) as {
      expo: { platforms: string[]; web?: unknown };
    };
    expect(appJson.expo.platforms).toEqual(["ios", "android"]);
    expect(appJson.expo.platforms).not.toContain("web");
    expect(appJson.expo.web).toBeUndefined();
  });
});
