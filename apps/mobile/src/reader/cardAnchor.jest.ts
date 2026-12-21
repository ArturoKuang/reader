import { parseViewerMessage } from "./bridge";
import { CARD_ANCHOR_SCRIPT } from "./cardAnchorScript";
import { cardPalette } from "../shared/cardPalette";
import { readingThemes } from "../shared/readingThemes";
import { pdfViewerHtml } from "./viewerHtml";

describe("passage card positioning", () => {
  test.each([
    [0, 10, 20, 30, 5],
    [90, 75, 10, 5, 30],
    [180, 60, 75, 30, 5],
    [270, 20, 60, 5, 30],
  ])("undoes PDF zoom and %i° rotation before painting an anchored mark", (degrees, x, y, w, h) => {
    const page = pdfViewerHtml();
    const place = new Function(page.slice(page.indexOf("function placePdfMark"), page.indexOf("const deferredMarks")) + "return placePdfMark;")();
    const style = {} as Record<string, string>;
    const box = { left: -48, top: 144, width: 720, height: 1050 };
    const rect = {
      left: box.left + x * box.width / 100, top: box.top + y * box.height / 100,
      width: w * box.width / 100, height: h * box.height / 100,
    };
    place({ style }, rect, box, degrees);
    expect(parseFloat(style.left)).toBeCloseTo(10);
    expect(parseFloat(style.top)).toBeCloseTo(20);
    expect(parseFloat(style.width)).toBeCloseTo(30);
    expect(parseFloat(style.height)).toBeCloseTo(5);
  });

  test("paints a hidden single-page PDF note when that page becomes visible", () => {
    const page = pdfViewerHtml();
    const run = new Function(page.slice(page.indexOf("function placePdfMark"), page.indexOf("function pdfHintResolves")) + `
      const highlights = new Map(), marks = [];
      const refreshCard = () => {};
      const escapeAttrValue = (id) => id;
      const decorateMark = () => {};
      const findQuoteSpan = () => ({ start: 0, end: 4 });
      const rangeFromIndexes = () => ({ getClientRects: () => [{ left: 5, top: 50, width: 30, height: 15 }] });
      const document = { createElement: () => ({ style: {}, dataset: {} }) };
      let visible = false;
      const element = {
        getBoundingClientRect: () => ({ left: 0, top: 0, width: visible ? 100 : 0, height: visible ? 500 : 0 }),
        querySelector: () => ({ querySelectorAll: () => [], append: (node) => marks.push(node) }),
      };
      const pages = [{ pageNumber: 4, element }];
      const located = paint({ id: "h_note", page: 4 });
      const whileHidden = marks.length;
      visible = true;
      paintVisibleMarks(4);
      paintVisibleMarks(4);
      return { located, whileHidden, marks };
    `);
    const result = run();
    expect(result).toMatchObject({ located: true, whileHidden: 0 });
    expect(result.marks).toHaveLength(1);
    expect(result.marks[0]).toMatchObject({ dataset: { id: "h_note" }, style: { left: "5%", top: "10%" } });
  });

  test("uses the last visible line of an EPUB frame at the current zoom and pan", () => {
    const window = {
      innerWidth: 800, innerHeight: 1200,
      visualViewport: { width: 400, height: 600, offsetLeft: 25, offsetTop: 100 },
    };
    const range = {
      startContainer: { ownerDocument: { defaultView: {
        frameElement: { getBoundingClientRect: () => ({ left: 45, top: 40 }) },
      } } },
      getClientRects: () => [
        { top: 0, bottom: 50, left: 0, right: 370 },
        { top: 80, bottom: 100, left: -60, right: 410 },
        { top: 130, bottom: 150, left: 10, right: 110 },
        { top: 700, bottom: 720, left: 30, right: 340 },
      ],
    };
    const measure = new Function("window", "range", CARD_ANCHOR_SCRIPT + "return rangeAnchor(range);");
    expect(measure(window, range)).toEqual({ top: 20 / 600, bottom: 90 / 600, x: 80 / 400 });
    window.visualViewport.offsetTop = 1000;
    expect(measure(window, range)).toBeUndefined();
  });

  test("sends only changed positions and stops watching immediately on dismissal", () => {
    const events = new Map<string, () => void>();
    let nextFrame: (() => void) | undefined;
    const window = {
      addEventListener: (event: string, callback: () => void) => events.set(event, callback),
      removeEventListener: (event: string) => events.delete(event),
    };
    const messages: unknown[] = [];
    const watch = new Function("window", "requestAnimationFrame", "emit", CARD_ANCHOR_SCRIPT + "return watchCard;")(
      window,
      (callback: () => void) => { nextFrame = callback; return 1; },
      (message: unknown) => messages.push(parseViewerMessage(JSON.stringify(message))),
    );
    const anchor = { top: 0.1, bottom: 0.25, x: 0.6 };
    let visible = true;
    let calls = 0;
    watch("h-2", () => { calls += 1; return visible ? anchor : undefined; });
    events.get("scroll")?.();
    nextFrame?.();
    expect(calls).toBe(1);
    expect(messages).toEqual([{ type: "card-position", id: "h-2", anchor }]);
    events.get("resize")?.();
    nextFrame?.();
    expect(messages).toHaveLength(1);
    visible = false;
    events.get("scroll")?.();
    nextFrame?.();
    expect(messages.at(-1)).toEqual({ type: "card-position", id: "h-2", anchor: null });
    events.get("scroll")?.();
    watch(null);
    nextFrame?.();
    expect(events.size).toBe(0);
    expect(calls).toBe(3);
    expect(messages).toHaveLength(2);
  });

  test("rejects malformed placement while preserving legacy open-highlight messages", () => {
    const tap = { type: "open-highlight", id: "h-1" };
    expect(parseViewerMessage(JSON.stringify(tap))).toEqual(tap);
    for (const anchor of [
      { top: 0.7, bottom: 0.3, x: 0.6 },
      { top: -1, bottom: 0.3, x: 0.6 },
      { top: 0.1, bottom: 0.3, x: "1" },
      { top: 0.1, bottom: 0.3, x: 1.2 },
      { top: 0.1, bottom: 0.3, x: 0.5, inline: "yes" },
    ]) {
      expect(parseViewerMessage(JSON.stringify({ ...tap, anchor }))).toBeNull();
      expect(parseViewerMessage(JSON.stringify({ ...tap, anchor, type: "card-position" }))).toBeNull();
    }
  });

  test.each(Object.values(readingThemes))("temporary word tint restores the original $id swatch and note rule", (theme) => {
    const colors = cardPalette(theme.background);
    const highlights = new Map([["h", { id: "h", hex: "#9672dd", hasNote: true }]]);
    const window = { addEventListener() {}, removeEventListener() {} };
    const draw = new Function("window", "highlights", "theme", CARD_ANCHOR_SCRIPT + `
      const requestAnimationFrame = () => 1;
      const results = [];
      const rgba = (hex, opacity) => ({ hex, opacity });
      const paint = (h) => {
        const mark = { style: {} };
        decorateMark(mark, h, theme);
        results.push(mark.style);
      };
      watchCard("h", () => null, true);
      watchCard(null);
      return results;
    `);
    const [lookup, restored] = draw(window, highlights, theme.id);
    expect(lookup.background).toMatchObject({ hex: colors.wordInk, opacity: 0.2 });
    expect(lookup.boxShadow).toContain(colors.wordInk);
    expect(restored.background.hex).toBe("#9672dd");
    expect(restored.boxShadow).toContain(colors.noteInk);
    expect(highlights.get("h")?.hex).toBe("#9672dd");
  });
});
