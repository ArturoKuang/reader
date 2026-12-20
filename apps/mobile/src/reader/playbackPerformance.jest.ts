import { describe, expect, test } from "@jest/globals";
import { PDF_RASTER_SCRIPT, PLAYBACK_SCRIPT } from "./playbackScript";
import { epubViewerHtml, pdfViewerHtml } from "./viewerHtml";
import { buildTtsPlan, elapsedPlanSeconds, skipBySeconds, totalPlanSeconds } from "../shared/ttsPlanner";

describe("playback work budgets", () => {
  test("10,000 sentence progress updates are constant cost and seeks are logarithmic", () => {
    const chunks = buildTtsPlan([{ page: 1, text: "A short sentence. ".repeat(10_000) }]);
    expect(chunks).toHaveLength(10_000);
    let reads = 0;
    const counted = new Proxy(chunks, {
      get(target, key, receiver) {
        if (typeof key === "string" && /^\d+$/.test(key)) reads++;
        return Reflect.get(target, key, receiver);
      },
    });
    for (let i = 0; i < counted.length; i++) {
      elapsedPlanSeconds(counted, i);
      totalPlanSeconds(counted);
    }
    expect(reads).toBeLessThanOrEqual(20_000);
    reads = 0;
    expect(skipBySeconds(counted, 9000, 15)).toBeGreaterThan(9000);
    expect(reads).toBeLessThan(18);
  });

  test("PDF line breaks separate spoken words and preserve DOM offsets", () => {
    const nodes = [
      { nodeName: "#text", nodeType: 3, length: 4, nodeValue: "One." },
      { nodeName: "BR", nodeType: 1 },
      { nodeName: "#text", nodeType: 3, length: 4, nodeValue: "Two." },
    ];
    const result = new Function("nodes", PLAYBACK_SCRIPT + `
      const NodeFilter = { SHOW_TEXT: 4, SHOW_ELEMENT: 1 };
      const root = { classList: { contains: () => true }, ownerDocument: {
        createTreeWalker() { let i = 0; return { nextNode: () => nodes[i++] }; },
        createRange() { return {
          setStart(node, n) { this.start = [nodes.indexOf(node), n] },
          setEnd(node, n) { this.end = [nodes.indexOf(node), n] }
        }; }
      }};
      return [pdfPlaybackText(root), playbackRange(root, 5, 9)];
    `)(nodes);
    expect(result).toEqual(["One. Two.", expect.objectContaining({ start: [2, 0], end: [2, 4] })]);
    const text = "  One. \n Two.   Three.";
    const chunks = buildTtsPlan([{ text }]);
    expect(chunks.map(({ start, end }) => text.slice(start, end))).toEqual(["One.", "Two.", "Three."]);
  });

  test("1,000 words on the last PDF page reuse one index, layer, sentence and word box", () => {
    const html = pdfViewerHtml();
    const paint = html.slice(html.indexOf("function paintPdfPacer("), html.indexOf("function schedulePdfPacerTick("));
    const split = html.slice(html.indexOf("function splitPacerSentences("), html.indexOf("function updateSpotlightVeils("));
    const metrics = new Function(PLAYBACK_SCRIPT + split + paint + `
      let walks = 0, boxes = 0, sentenceReads = 0, ranges = 0;
      const NodeFilter = { SHOW_TEXT: 4, SHOW_ELEMENT: 1 };
      const rect = { top: 10, left: 0, width: 50, height: 10, bottom: 20 };
      const window = { innerHeight: 700 };
      const doc = {
        createTreeWalker() {
          walks++;
          let i = 0;
          return { nextNode: () => i++ < 1000 ? { nodeType: 3, length: 5 } : null };
        },
        createRange() { return {
          setStart() {}, setEnd() { this.isSentence = ++ranges === 1; },
          getClientRects() { if (this.isSentence) sentenceReads++; return [rect]; }
        }; },
        createElement() { boxes++; return { style: {}, append() {}, remove() {} }; }
      };
      const page = { element: { getBoundingClientRect: () => rect, append() {} },
        textLayer: { ownerDocument: doc, classList: { contains: () => true } } };
      const pages = new Array(10000).fill(null);
      pages[9999] = page;
      function focusPdfPassage() {}
      function updateSpotlightVeils() {}
      const sentences = splitPacerSentences("word ".repeat(1000));
      sentences[0].page = page;
      const pdfPacer = { active: true, sentenceIndex: 0, sentences, spotlight: true };
      for (let i = 0; i < 1000; i++) { pdfPacer.wordIndex = i; paintPdfPacer(); }
      clearPassage();
      return { walks, boxes, sentenceReads, released: !passage && !spans.length };
    `)();
    expect(metrics).toMatchObject({ walks: 1, boxes: 3, sentenceReads: 1, released: true });
  });

  test("replaying a finished PDF restarts at the first word without stacking timers", () => {
    const html = pdfViewerHtml();
    const runtime = html.slice(html.indexOf("function schedulePdfPacerTick("), html.indexOf("function pageRecord("));
    const result = new Function(runtime + `
      const pdfPacer = { active: true, playing: true, sentenceIndex: 1, wordIndex: 1,
        sentences: [{ words: [{}] }, { words: [{}, {}] }] };
      const timers = new Set();
      function setTimeout(callback) { timers.add(callback); return callback; }
      function clearTimeout(callback) { timers.delete(callback); }
      function paintPdfPacer() {}
      function emitPdfPacerState() {}
      function pacerEffectiveWpm() { return 320; }
      function pacerWordDwellMs() { return 200; }
      function perfNow() { return 1; }
      schedulePdfPacerTick();
      const last = pdfPacer.timer;
      timers.delete(last);
      last();
      const ended = !pdfPacer.playing && !timers.size;
      resumePdfPacer();
      resumePdfPacer();
      const count = timers.size;
      pausePdfPacer();
      return [ended, pdfPacer.sentenceIndex, pdfPacer.wordIndex, count, timers.size];
    `)();
    expect(result).toEqual([true, 0, 0, 1, 0]);
  });

  test("EPUB follows only when the active word leaves the outer viewport", () => {
    const html = epubViewerHtml();
    const runtime = html.slice(html.indexOf("function revealEpub("), html.indexOf("function paintEpubPacer("));
    const result = new Function(runtime + `
      const window = { innerWidth: 390, innerHeight: 640 };
      const moves = [];
      const view = { renderer: { async scrollToAnchor(range) { moves.push(range); } } };
      const rect = { left: 430, top: 10, bottom: 40 };
      revealEpub(rect, "next column", { left: 0, top: 0 });
      revealEpub(rect, "in view", { left: -390, top: 0 });
      return moves;
    `)();
    expect(result).toEqual(["next column"]);
  });

  test("a 500-page PDF rasterizes nearby pages only and releases distant pixels", async () => {
    const run = new Function(`
      return async () => {
        ${PDF_RASTER_SCRIPT}
        let notify, renders = 0;
        const window = { devicePixelRatio: 4 };
        class IntersectionObserver {
          constructor(callback) { notify = callback; }
          observe() {}
        }
        const observe = observePdfPages();
        const canvases = [];
        const pdfPage = { cleanup() {}, render({ canvas }) {
          if (canvas.style.visibility !== "hidden") throw new Error("Exposed unfinished PDF page");
          renders++;
          return { promise: Promise.resolve() };
        } };
        for (let i = 0; i < 500; i++) {
          const canvas = { width: 0, style: {}, getContext() {} };
          canvases.push(canvas);
          await observe(canvas, canvas, pdfPage, { width: 1000, height: 2000 }, i === 0);
        }
        const pixels = canvases[0].width * canvases[0].height;
        notify([{ target: canvases[0], isIntersecting: false }, { target: canvases[499], isIntersecting: true }]);
        await Promise.resolve();
        return { renders, pixels, visibility: canvases[499].style.visibility, first: canvases[0].width, last: canvases[499].width };
      };
    `)();
    const result = await run();
    expect(result.renders).toBe(2);
    expect(result.visibility).toBe("visible");
    expect(result.pixels).toBeLessThanOrEqual(4_000_000);
    expect(result.first).toBe(0);
    expect(result.last).toBeGreaterThan(0);
  });
});
