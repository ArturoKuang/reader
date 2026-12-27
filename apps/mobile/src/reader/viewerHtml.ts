import { lineHeightNumber, marginPx } from "../shared/settings";
import { readingThemes } from "../shared/readingThemes";
import { HELP_VIEWER_SCRIPT } from "./helpViewer.generated";
import { MARK_SCRIPT } from "./markScript";
import { buildMarkdownViewer } from "./markdownViewerHtml";
import { CONTINUOUS_PACER_SCRIPT, PLAYBACK_SCRIPT, PDF_RASTER_SCRIPT } from "./playbackScript";

export const SHARED_VIEWER_SCRIPT = `
${HELP_VIEWER_SCRIPT}
const OPACITY = 0.38;
function emit(message) {
  const raw = JSON.stringify(message);
  if (window.ReactNativeWebView) window.ReactNativeWebView.postMessage(raw);
}
let placeTimer = 0;
let restingPlace = null;
// Once the page has come to rest, the app learns which line is at the top of it.
// While help is open, that waits until the text is back in place.
function restAt(place) {
  clearTimeout(placeTimer);
  restingPlace = place;
  placeTimer = setTimeout(() => {
    if (help.active) return;
    restingPlace = null;
    const at = place();
    if (at) emit({ type: "place", ...at });
  }, 250);
}
function helpClosed() {
  if (restingPlace) restAt(restingPlace);
}
// What the phone lays over the page: the clock at the top, the home bar at the bottom, and at the
// start of a scrolling page the room its controls take.
let room = { top: 0, bottom: 0, start: 0 };
function setRoom({ top, bottom, start }) {
  room = { top, bottom, start };
  for (const [side, size] of Object.entries(room)) document.documentElement.style.setProperty("--room-" + side, size + "px");
}
// The controls step aside once the reader moves on. A page that follows a voice moves by itself.
let draggedFrom = null, movedOn = false;
document.addEventListener("touchstart", () => { draggedFrom = null; movedOn = false; }, { capture: true, passive: true });
document.addEventListener("touchmove", () => { if (!movedOn) draggedFrom ??= window.scrollY; }, { capture: true, passive: true });
window.addEventListener("scroll", () => {
  if (draggedFrom === null || Math.abs(window.scrollY - draggedFrom) <= 24) return;
  draggedFrom = null;
  movedOn = true;
  emit({ type: "moved" });
}, { passive: true });
const COVER_WIDTH = 360;
function emitCover(canvas) {
  emit({ type: "cover", jpeg: canvas.toDataURL("image/jpeg", 0.82).split(",")[1] });
}
function graphemeParts(text) {
  if (typeof Intl !== "undefined" && typeof Intl.Segmenter === "function") {
    try {
      const parts = [];
      for (const piece of new Intl.Segmenter(undefined, { granularity: "grapheme" }).segment(text)) {
        parts.push(piece.segment);
      }
      return parts;
    } catch (error) {
      /* Chromium has Segmenter; keep the hand-written walk if it throws. */
    }
  }
  const ZWJ = 0x200d;
  const points = [];
  for (let index = 0; index < text.length; ) {
    const codePoint = text.codePointAt(index) || 0;
    points.push(codePoint);
    index += codePoint > 0xffff ? 2 : 1;
  }
  const regional = (codePoint) => codePoint >= 0x1f1e6 && codePoint <= 0x1f1ff;
  const extendsCluster = (codePoint) =>
    /\\p{M}/u.test(String.fromCodePoint(codePoint)) ||
    (codePoint >= 0xfe00 && codePoint <= 0xfe0f) ||
    (codePoint >= 0xe0100 && codePoint <= 0xe01ef) ||
    (codePoint >= 0x1f3fb && codePoint <= 0x1f3ff);
  const parts = [];
  let cursor = 0;
  while (cursor < points.length) {
    let end = cursor + 1;
    if (regional(points[cursor]) && regional(points[cursor + 1])) end = cursor + 2;
    else {
      while (end < points.length) {
        const current = points[end];
        if (extendsCluster(current)) {
          end += 1;
          continue;
        }
        if (current === ZWJ && end + 1 < points.length) {
          end += 2;
          continue;
        }
        break;
      }
    }
    parts.push(String.fromCodePoint.apply(null, points.slice(cursor, end)));
    cursor = end;
  }
  return parts;
}
function lastGraphemes(text, count) {
  const parts = graphemeParts(text);
  return parts.slice(Math.max(0, parts.length - count)).join("");
}
function firstGraphemes(text, count) {
  return graphemeParts(text).slice(0, count).join("");
}
function plainText(root) {
  let text = "";
  const walker = root.ownerDocument.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let node;
  while ((node = walker.nextNode())) text += node.nodeValue || "";
  return text;
}
function rangeFromIndexes(root, start, end) {
  const doc = root.ownerDocument;
  const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let seen = 0;
  let startNode = null;
  let startOffset = 0;
  let endNode = null;
  let endOffset = 0;
  let node;
  while ((node = walker.nextNode())) {
    const value = node.nodeValue || "";
    const next = seen + value.length;
    if (!startNode && next > start) {
      startNode = node;
      startOffset = start - seen;
    }
    if (next >= end) {
      endNode = node;
      endOffset = end - seen;
      break;
    }
    seen = next;
  }
  if (!startNode || !endNode) return null;
  const range = doc.createRange();
  range.setStart(startNode, startOffset);
  range.setEnd(endNode, Math.min(endOffset, (endNode.nodeValue || "").length));
  return range;
}
function escapeAttrValue(value) {
  if (typeof CSS !== "undefined" && typeof CSS.escape === "function") return CSS.escape(String(value));
  return String(value).replace(/["\\\\]/g, "\\\\$&");
}
function perfNow() {
  return typeof performance !== "undefined" && typeof performance.now === "function" ? performance.now() : Date.now();
}
function findQuoteOccurrences(text, quote, prefix, suffix) {
  const needle = typeof quote === "string" ? quote.trim() : "";
  if (!needle) return [];
  const hasContext = !!(prefix || suffix);
  function scan(requireContext) {
    const matches = [];
    let from = 0;
    const step = Math.max(needle.length, 1);
    while (from <= text.length) {
      const index = text.indexOf(needle, from);
      if (index < 0) break;
      if (!hasContext) {
        matches.push(index);
      } else {
        const prefixOk = !prefix || (index >= prefix.length && text.slice(index - prefix.length, index) === prefix);
        const afterStart = index + needle.length;
        const suffixOk = !suffix || text.slice(afterStart, afterStart + suffix.length) === suffix;
        if (requireContext) {
          if (prefixOk && suffixOk) matches.push(index);
        } else if (!prefixOk || !suffixOk) {
          matches.push(index);
        }
      }
      from = index + step;
    }
    return matches;
  }
  if (hasContext) {
    const exact = scan(true);
    if (exact.length > 0) return exact;
  }
  return scan(false);
}
function findQuote(text, quote, prefix, suffix) {
  const matches = findQuoteOccurrences(text, quote, prefix, suffix);
  return matches.length > 0 ? matches[0] : null;
}
function findQuoteSpan(text, quote, prefix, suffix) {
  const needle = typeof quote === "string" ? quote.trim() : "";
  if (!needle) return null;
  const start = findQuote(text, needle, prefix, suffix);
  const end = start + needle.length;
  const settled = start !== null && (!prefix || text.slice(0, start).endsWith(prefix)) && (!suffix || text.startsWith(suffix, end));
  // The Mac keeps the line breaks of a PDF, and a phone page has none.
  return (settled ? null : ReaderHelp.looseSpan(text, needle, prefix || "", suffix || "")) || (start === null ? null : { start, end, needle });
}
${MARK_SCRIPT}
function looksLikePath(value) {
  return /\/|\.(x?html?|xml)$/i.test(value);
}
function epubSectionLabel(raw, index, doc) {
  const heading = doc && (doc.querySelector("h1") && (doc.querySelector("h1").textContent || "").trim() || (doc.title || "").trim());
  const candidate = (heading || raw || "").trim();
  if (candidate && !looksLikePath(candidate)) return candidate;
  return "Chapter " + (index + 1);
}
function rgba(hex, opacity = OPACITY) {
  const value = parseInt(hex.slice(1), 16);
  return "rgba(" + ((value >> 16) & 255) + "," + ((value >> 8) & 255) + "," + (value & 255) + "," + opacity + ")";
}
const READING_THEMES = ${JSON.stringify(readingThemes)};
const READING_SERIF = "'Iowan Old Style', 'Palatino Linotype', Palatino, Georgia, serif";
const FONT_STACKS = {
  original: "",
  serif: "Georgia, 'New York', 'Iowan Old Style', 'Times New Roman', serif",
  sans: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Roboto, sans-serif",
  charter: "Charter, 'Bitstream Charter', Georgia, serif",
  mono: "ui-monospace, 'SF Mono', Menlo, Consolas, monospace",
};
const LINE_HEIGHTS = ${JSON.stringify({ tight: lineHeightNumber("tight"), comfortable: lineHeightNumber("comfortable"), loose: lineHeightNumber("loose") })};
const MARGINS_PX = ${JSON.stringify({ narrow: marginPx("narrow"), normal: marginPx("normal"), wide: marginPx("wide") })};
${PLAYBACK_SCRIPT}
function clampPacerWpm(wpm) {
  if (typeof wpm !== "number" || !Number.isFinite(wpm)) return 320;
  return Math.min(700, Math.max(150, Math.round(wpm)));
}
function pacerEffectiveWpm(baseWpm, elapsedSec, rampEnabled, targetWpm) {
  const base = clampPacerWpm(baseWpm);
  if (!rampEnabled || elapsedSec <= 0) return base;
  const ceiling = Math.max(base, clampPacerWpm(targetWpm || 450));
  const steps = Math.floor(elapsedSec / 120);
  if (steps <= 0) return base;
  return Math.min(ceiling, base + steps * 15);
}
function pacerWordDwellMs(word, trailing, isLast, wpm) {
  const speed = clampPacerWpm(wpm);
  const baseMs = 60000 / speed;
  const letters = (word || "").replace(/[^0-9A-Za-z\\u00C0-\\u024F]/g, "");
  const len = letters.length;
  let lengthFactor = 1.0;
  if (len <= 3) lengthFactor = 0.86;
  else if (len >= 8) lengthFactor = 1.0 + Math.min(0.45, (len - 7) * 0.06);
  let dwell = baseMs * lengthFactor;
  const boundary = (trailing || "").trim();
  if (/[.!?…]/.test(boundary)) dwell += baseMs * 0.95;
  else if (/[,;:—–-]/.test(boundary)) dwell += baseMs * 0.45;
  if (isLast) dwell += baseMs * 0.35;
  return Math.max(60, Math.round(dwell));
}
function splitPacerSentences(text) {
  if (!text || !text.trim()) return [];
  const sentences = [];
  const sentenceRegex = /[^.!?\\n]+(?:[.!?…]+["')\\]”’]*|\\n+|$)/g;
  let match;
  while ((match = sentenceRegex.exec(text)) !== null) {
    const raw = match[0];
    if (!raw.trim()) continue;
    const lead = raw.length - raw.trimStart().length;
    const trimmed = raw.trim();
    const start = match.index + lead;
    const end = start + trimmed.length;
    sentences.push({
      start, end,
      get words() {
        const words = pacerWords(text, start, end);
        Object.defineProperty(this, "words", { value: words });
        return words;
      },
    });
  }
  return sentences;
}
function pacerWords(text, start, end) {
  const slice = text.slice(start, end);
  const words = [];
  const wordRegex = /\\S+/g;
  let match;
  while ((match = wordRegex.exec(slice)) !== null) {
    const token = match[0];
    const punct = token.match(/([,.;:!?…—–-]+["')\\]”’]*)$/)?.[1] || "";
    const wordStart = start + match.index;
    const previous = words[words.length - 1];
    if (previous) previous.trailing += text.slice(previous.end, wordStart);
    words.push({ start: wordStart, end: wordStart + token.length,
      word: token.slice(0, token.length - punct.length) || token, trailing: punct });
  }
  return words;
}
function updateSpotlightVeils(doc, enabled, rects) {
  if (!doc || !doc.body) return;
  let host = doc.getElementById("reader-pacer-spotlight");
  if (!enabled || !rects || !rects.length) {
    if (host) host.remove();
    return;
  }
  let minTop = Infinity;
  let maxBottom = -Infinity;
  for (const r of rects) {
    if (r.top < minTop) minTop = r.top;
    if (r.bottom > maxBottom) maxBottom = r.bottom;
  }
  const win = doc.defaultView || window;
  const viewH = win.innerHeight || 0;
  if (!Number.isFinite(minTop) || !Number.isFinite(maxBottom) || viewH <= 0) {
    if (host) host.remove();
    return;
  }
  if (!host) {
    host = doc.createElement("div");
    host.id = "reader-pacer-spotlight";
    host.style.cssText = "position:fixed;inset:0;pointer-events:none;z-index:2147482998;";
    const topEl = doc.createElement("div");
    topEl.style.cssText = "position:fixed;left:0;right:0;top:0;background:rgba(15,18,30,0.34);pointer-events:none;";
    const botEl = doc.createElement("div");
    botEl.style.cssText = "position:fixed;left:0;right:0;background:rgba(15,18,30,0.34);pointer-events:none;";
    host.append(topEl, botEl);
    doc.body.append(host);
  }
  const pad = 14;
  const topH = Math.max(0, Math.min(viewH, minTop - pad));
  const botTop = Math.max(0, Math.min(viewH, maxBottom + pad));
  host.children[0].style.height = topH + "px";
  host.children[1].style.top = botTop + "px";
  host.children[1].style.height = Math.max(0, viewH - botTop) + "px";
}
`;

export function pdfViewerHtml(): string {
  return `<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<style>
  html, body { margin: 0; -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; }
  html { scroll-padding-top: calc(var(--room-top, 0px) + 8px); }
  #pages { position: relative; padding: calc(var(--room-top, 0px) + var(--room-start, 0px) + 12px) 0 calc(var(--room-bottom, 0px) + 120px); }
  .page { position: relative; margin: 0 auto 16px; box-shadow: 0 1px 4px rgba(0,0,0,.12); }
  .page > canvas { display: block; width: 100%; height: 100%; }
  /* pdf.js 4.10 sizes spans as calc(var(--scale-factor) * Npx) and then scale(1/minFontSize). --scale-factor is the viewport scale, set on each page. */
  .textLayer { position: absolute; text-align: initial; inset: 0; overflow: hidden; line-height: 1; -webkit-text-size-adjust: none; text-size-adjust: none; transform-origin: 0 0; z-index: 2; -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; }
  .textLayer :is(span, br) { color: transparent; position: absolute; white-space: pre; transform-origin: 0% 0%; -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; }
  .marks { position: absolute; inset: 0; z-index: 1; pointer-events: none; }
  .mark { position: absolute; border-radius: 2px; }
  .page.cut { background: none; box-shadow: none; }
  .page.cut > canvas { display: none; }
  .page.cut .textLayer { overflow: visible; }
  .slice { position: absolute; left: 0; right: 0; overflow: hidden; box-shadow: 0 1px 4px rgba(0,0,0,.12); }
  .slice[hidden] { display: none; }
  .slice canvas { position: absolute; left: 0; width: 100%; }
  .find-mark { position: absolute; border-radius: 2px; background: rgba(242, 201, 76, 0.52); }
  .find-mark.active { background: rgba(29, 99, 216, 0.42); outline: 2px solid #1D63D8; }
  body.pdf-single .page { display: none; }
  body.pdf-single .page.pdf-active-page { display: block; }
</style>
</head>
<body>
<div id="pages"></div>
<script>
if (typeof Promise.try !== "function") {
  Promise.try = function (callbackfn) {
    "use strict";
    if (typeof callbackfn !== "function") {
      throw new TypeError("Promise.try requires a function");
    }
    var args = Array.prototype.slice.call(arguments, 1);
    return new Promise(function (resolve) {
      resolve(callbackfn.apply(undefined, args));
    });
  };
}
</script>
<script type="module">
import * as pdfjs from "./pdfjs/pdf.min.mjs";
${SHARED_VIEWER_SCRIPT}
${PDF_RASTER_SCRIPT}
const pages = [];
const highlights = new Map();
let workerObjectUrl = null;
let lastEmittedPdfPage = null;
let openedPdf = null;
let pdfScrollRaf = 0;
let pdfListenersBound = false;
function buildPacerPlan() {
  const list = [];
  for (const page of pages) {
    const pageSentences = splitPacerSentences(page.playbackText);
    for (const s of pageSentences) {
      s.page = page;
      list.push(s);
    }
  }
  const curPage = currentPdfPage();
  return { sentences: list, first: list.findIndex((s) => s.page.pageNumber >= curPage) };
}
function paintPacer() {
  const item = pacer.sentences[pacer.sentenceIndex];
  if (!pacer.active || !item) return;
  const page = item.page;
  focusPdfPassage(page);
  paintPassage(page.textLayer, item, item.words[pacer.wordIndex], pacer.spotlight, page.element, revealPassage);
}
${CONTINUOUS_PACER_SCRIPT}
function pageRecord(element) {
  return pages.find((page) => page.element === element);
}
// Text ranges are already zoomed, rotated and moved by an opening on the page. This is
// where a rectangle is on the untransformed page, in fractions of its size.
function onPdfPage(page, rect) {
  const box = page.element.getBoundingClientRect();
  let x = (rect.left - box.left) / box.width;
  let y = (rect.top - box.top) / box.height;
  let w = rect.width / box.width;
  let h = rect.height / box.height;
  for (let turn = 0; turn < ((page.rotation || 0) % 360) / 90; ++turn) {
    [x, y, w, h] = [y, 1 - x - w, h, w];
  }
  if (page.paper) {
    const tall = page.element.offsetHeight;
    y = page.paper.settle((y + h / 2) * tall) / tall - h / 2;
  }
  return [x, y, w, h];
}
function placePdfMark(mark, rect, page) {
  const [x, y, w, h] = onPdfPage(page, rect);
  mark.style.left = x * 100 + "%";
  mark.style.top = y * 100 + "%";
  mark.style.width = w * 100 + "%";
  mark.style.height = h * 100 + "%";
  page.paper?.adopt(mark);
}
function pdfRects(page, lines) {
  const { offsetWidth, offsetHeight } = page.element;
  return lines.map((line) => {
    const [x, y, w, h] = onPdfPage(page, { left: line.left, top: line.top, width: line.right - line.left, height: line.bottom - line.top });
    const [x1, y1] = page.viewport.convertToPdfPoint(x * offsetWidth, y * offsetHeight);
    const [x2, y2] = page.viewport.convertToPdfPoint((x + w) * offsetWidth, (y + h) * offsetHeight);
    return [Math.min(x1, x2), Math.min(y1, y2), Math.max(x1, x2), Math.max(y1, y2)];
  });
}
// Pages hidden by single-page mode have no measurable text rectangles.
const deferredMarks = new Set();
function paintVisibleMarks(pageNumber) {
  for (const id of Array.from(deferredMarks)) {
    const item = highlights.get(id);
    if (item && (!pageNumber || !item.page || item.page === pageNumber)) paint(item);
  }
}
function paint(highlight, ignorePageHint) {
  deferredMarks.delete(highlight.id);
  highlights.set(highlight.id, highlight);
  const selector = '[data-id="' + escapeAttrValue(highlight.id) + '"]';
  let painted = 0;
  for (const page of pages) {
    const marks = page.element.querySelector(".marks");
    marks.querySelectorAll(selector).forEach((node) => node.remove());
    if (!ignorePageHint && highlight.page && page.pageNumber !== highlight.page) continue;
    const span = findQuoteSpan(page.text, highlight.quote, highlight.prefix, highlight.suffix);
    if (!span) continue;
    const layer = page.textLayer;
    const range = rangeFromIndexes(layer, span.start, span.end);
    if (!range) continue;
    const box = page.element.getBoundingClientRect();
    if (!box.width || !box.height) {
      deferredMarks.add(highlight.id);
      continue;
    }
    for (const rect of markRects(highlight, range.getClientRects())) {
      const mark = document.createElement("div");
      mark.className = "mark";
      mark.dataset.id = highlight.id;
      decorateMark(mark, highlight, false, true); // The page stays white.
      placePdfMark(mark, rect, page);
      marks.append(mark);
      painted += 1;
    }
  }
  return painted > 0 || deferredMarks.has(highlight.id);
}
function pdfHintResolves(highlight) {
  if (!highlight.page) return false;
  const page = pages.find((item) => item.pageNumber === highlight.page);
  if (!page) return false;
  return findQuoteSpan(page.text, highlight.quote, highlight.prefix, highlight.suffix) !== null;
}
function restoreHighlight(highlight) {
  if (pdfHintResolves(highlight) && paint(highlight)) return;
  const located = locate(Object.assign({ reason: "restore" }, highlight));
  if (located.found) {
    const updated = Object.assign({}, highlight, {
      page: located.page,
      section: located.section,
      prefix: located.prefix,
      suffix: located.suffix,
      rects: located.rects && located.rects.length ? located.rects : highlight.rects,
    });
    paint(updated, true);
    emit(located);
  } else {
    paint(highlight, true);
  }
}
function removeHighlight(id) {
  highlights.delete(id);
  deferredMarks.delete(id);
  document.querySelectorAll('[data-id="' + escapeAttrValue(id) + '"]').forEach((node) => node.remove());
}
function locate(request) {
  for (const page of pages) {
    const span = findQuoteSpan(page.text, request.quote, request.prefix, request.suffix);
    if (!span) continue;
    const range = rangeFromIndexes(page.textLayer, span.start, span.end);
    const rects = range ? pdfRects(page, lineBoxes(range.getClientRects())) : [];
    const before = page.text.slice(0, span.start);
    const after = page.text.slice(span.end);
    return {
      type: "located",
      id: request.id,
      found: true,
      page: page.pageNumber,
      section: "Page " + page.pageNumber,
      prefix: lastGraphemes(before, 80),
      suffix: firstGraphemes(after, 80),
      rects,
      reason: request.reason || "request",
    };
  }
  return { type: "located", id: request.id, found: false, prefix: request.prefix, suffix: request.suffix, rects: [], reason: request.reason || "request" };
}
// A page's text is measured the first time it is needed, upright and in one piece.
function flowOf(page) {
  if (page.flow) return page.flow;
  const { transform } = page.element.style;
  page.element.style.transform = "";
  const flow = new ReaderHelp.Flow(page.textLayer, { pdf: true });
  page.element.style.transform = transform;
  if (page.element.offsetHeight) page.flow = flow;
  return flow;
}
function pageOf(flow) {
  return pages.find((page) => page.textLayer === flow.root);
}
const help = new ReaderHelp.Help({
  closed: helpClosed,
  parent: document.body,
  scroller: document.scrollingElement,
  covered: () => room,
  column: (flow) => pageOf(flow).element.getBoundingClientRect(),
  aside(distance) {
    document.getElementById("pages").style.left = distance ? -distance + "px" : "";
  },
  paper: true,
  flowAt(element) {
    const page = pageRecord(element.closest(".page"));
    return page ? flowOf(page) : null;
  },
  place({ flow, start, end }) {
    const page = pageOf(flow);
    return {
      page: page.pageNumber, section: "Page " + page.pageNumber,
      offset: pdfPlaybackIndex(page.textLayer, flow.range(start, end)),
      rects: pdfRects(page, flow.lines(start, end)),
    };
  },
  find(id) {
    const item = highlights.get(id);
    for (const page of item ? [pages[item.page - 1], ...pages] : []) {
      const span = page && findQuoteSpan(page.text, item.quote, item.prefix, item.suffix);
      const flow = span && flowOf(page);
      if (flow) return { flow, start: flow.fromPlain(span.start), end: flow.fromPlain(span.end, true) };
    }
    return null;
  },
  search(quote) {
    const here = currentPdfPage();
    for (const number of [here, here - 1, here + 1]) {
      const flow = pages[number - 1] && flowOf(pages[number - 1]);
      const span = flow && flow.find(quote, { start: 0, end: flow.text.length });
      if (span) return { flow, ...span };
    }
    return null;
  },
  open(flow, index, last) {
    const page = pageOf(flow);
    if (page.rotation) return null;
    const line = flow.lines(Math.max(flow.paragraphAt(index - 1).start, index - 80), index).pop();
    if (!line) return null;
    const tall = line.bottom - line.top;
    const middle = line.top + tall / 2;
    const next = flow.lines(index, Math.min(flow.text.length, index + 400)).find((box) => box.top + tall / 2 > middle + tall * 0.6);
    const from = middle + tall * 0.2;
    page.paper ||= new ReaderHelp.Paper({ element: page.element, textLayer: page.textLayer, bottom: () => 16 });
    return page.paper.open(from, Math.max(from, next ? next.top + (next.bottom - next.top) * 0.3 : line.bottom + tall * 0.2), last);
  },
  moved(openings, settled) {
    if (settled) refreshPdfPlayback();
  },
  tap(x, y) {
    const id = highlightIdAtPoint(x, y);
    emit(id ? { type: "open-highlight", id } : { type: "tap-center" });
  },
  emit,
});
help.watch(document);
function pdfPlaybackIndex(root, range) {
  let count = 0;
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
  let node;
  while ((node = walker.nextNode()) && node !== range?.startContainer) count += node.nodeName === "BR" ? 1 : (node.nodeValue || "").length;
  return count + (range?.startOffset || 0);
}
function refreshPdfPlayback() {
  if (!passage) return;
  const { root, item } = passage;
  const page = pages.find((entry) => entry.textLayer === root);
  clearPassage();
  if (pacer.active) paintPassage(root, item, item.words[pacer.wordIndex], pacer.spotlight, page.element, null);
  else paintPassage(root, item, null, false, page.element, null);
}

function currentPdfPage() {
  if (document.body.classList.contains("pdf-single")) return pdfCurrentPage;
  let low = 0, high = pages.length;
  while (low < high) {
    const mid = (low + high) >>> 1;
    if (pages[mid].element.getBoundingClientRect().bottom + (pages[mid].paper?.grown || 0) <= room.top) low = mid + 1;
    else high = mid;
  }
  let best = pages[low]?.pageNumber || 1;
  let bestVisible = 0;
  for (let i = low; i < pages.length; i++) {
    const page = pages[i];
    if (page.element.getBoundingClientRect().top >= window.innerHeight) break;
    const rect = page.element.getBoundingClientRect();
    const visible = Math.min(rect.bottom, window.innerHeight) - Math.max(rect.top, room.top);
    if (visible > bestVisible) {
      bestVisible = visible;
      best = page.pageNumber;
    }
  }
  return best;
}
function emitPdfLocation(force) {
  const page = currentPdfPage();
  if (!force && page === lastEmittedPdfPage) return;
  lastEmittedPdfPage = page;
  emit({ type: "location", format: "pdf", page, pageCount: pages.length });
  restAt(pdfPlace);
}
// The first text below the clock.
function pdfPlace() {
  const page = pages[currentPdfPage() - 1];
  if (!page) return null;
  let offset = 0;
  if (!page.rotation && page.element.getBoundingClientRect().top < room.top) {
    const walker = document.createTreeWalker(page.textLayer, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (node.nodeType === 3 && node.data.trim() && node.parentElement.getBoundingClientRect().bottom > room.top + 8) break;
      offset += node.nodeName === "BR" ? 1 : (node.nodeValue || "").length;
    }
  }
  return { page: page.pageNumber, offset };
}
async function drawPdfCover() {
  const page = await openedPdf.getPage(1);
  const viewport = page.getViewport({ scale: COVER_WIDTH / page.getViewport({ scale: 1 }).width });
  const canvas = document.createElement("canvas");
  canvas.width = COVER_WIDTH;
  canvas.height = Math.round(viewport.height);
  await page.render({ canvasContext: canvas.getContext("2d"), viewport, canvas }).promise;
  emitCover(canvas);
}
function onPdfScroll() {
  restAt(pdfPlace);
  if (pdfScrollRaf) return;
  pdfScrollRaf = requestAnimationFrame(() => {
    pdfScrollRaf = 0;
    emitPdfLocation(false);
    if (pacer.active && pacer.spotlight && passage) {
      updateSpotlightVeils(document, true, passage.range.getClientRects());
    }
  });
}
function focusPdfPassage(page) {
  if (passage?.root === page.textLayer || lastEmittedPdfPage === page.pageNumber) return;
  showPdfSinglePage(page.pageNumber);
  gotoPdf(page.pageNumber);
}
function gotoPdf(page) {
  const target = pages[page - 1];
  if (target) target.element.scrollIntoView();
  emitPdfLocation(true);
}
function selectQuotePdf(request) {
  const quote = typeof request.quote === "string" ? request.quote.trim() : "";
  if (!quote) return;
  const prefix = typeof request.prefix === "string" ? request.prefix : "";
  const suffix = typeof request.suffix === "string" ? request.suffix : "";
  const target = Number.isInteger(request.occurrence) && request.occurrence > 0 ? request.occurrence : 1;
  let seen = 0;
  for (const page of pages) {
    const matches = findQuoteOccurrences(page.text, quote, prefix, suffix);
    if (seen + matches.length < target) {
      seen += matches.length;
      continue;
    }
    const index = matches[target - seen - 1];
    page.element.scrollIntoView();
    emitPdfLocation(true);
    const flow = flowOf(page);
    help.select({ flow, start: flow.fromPlain(index), end: flow.fromPlain(index + quote.length, true) });
    return;
  }
  emit({ type: "error", message: "select-quote: quote not found" });
}
async function openPdf(base64, workerSource, startPage) {
  const openStartedAt = perfNow();
  if (workerObjectUrl) {
    URL.revokeObjectURL(workerObjectUrl);
    workerObjectUrl = null;
  }
  const blob = new Blob([workerSource], { type: "text/javascript" });
  workerObjectUrl = URL.createObjectURL(blob);
  pdfjs.GlobalWorkerOptions.workerSrc = workerObjectUrl;
  lastEmittedPdfPage = null;
  help.close();
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index);
  const pdf = await pdfjs.getDocument({ data: bytes }).promise;
  openedPdf = pdf;
  const host = document.getElementById("pages");
  host.replaceChildren();
  pages.length = 0;
  const slices = [];
  const across = document.documentElement.clientWidth;
  // On a wide window the page leaves room for help beside it, as long as its print stays easy to read.
  const width = across - ReaderHelp.LANE >= 740 ? across - ReaderHelp.LANE : Math.max(across - 24, 280);
  // Extract PDF outline (TOC) when available.
  try {
    const outline = await pdf.getOutline();
    if (Array.isArray(outline) && outline.length > 0) {
      const tocItems = [];
      let counter = 0;
      async function walkOutline(nodes, level) {
        for (const node of nodes) {
          let pageNum;
          try {
            let dest = node.dest;
            if (typeof dest === "string") dest = await pdf.getDestination(dest);
            if (Array.isArray(dest) && dest[0]) {
              const refIdx = await pdf.getPageIndex(dest[0]);
              if (typeof refIdx === "number") pageNum = refIdx + 1;
            }
          } catch (e) {}
          tocItems.push({
            id: "pdf-toc-" + (counter++),
            label: String(node.title || "Untitled").trim(),
            level,
            page: pageNum,
          });
          if (Array.isArray(node.items) && node.items.length > 0) {
            await walkOutline(node.items, Math.min(level + 1, 4));
          }
        }
      }
      await walkOutline(outline, 1);
      emit({ type: "toc", items: tocItems });
    }
  } catch (e) {}
  const observe = observePdfPages();
  let firstRenderReported = false;
  for (let number = 1; number <= pdf.numPages; number += 1) {
    const pdfPage = await pdf.getPage(number);
    const unscaled = pdfPage.getViewport({ scale: 1, rotation: 0 });
    const viewport = pdfPage.getViewport({ scale: width / unscaled.width, rotation: 0 });
    const element = document.createElement("div");
    element.className = "page";
    element.style.width = viewport.width + "px";
    element.style.height = viewport.height + "px";
    element.style.setProperty("--scale-factor", String(viewport.scale));
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 0;
    canvas.style.width = viewport.width + "px";
    canvas.style.height = viewport.height + "px";
    element.append(canvas);
    const textLayer = document.createElement("div");
    textLayer.className = "textLayer";
    element.append(textLayer);
    const marks = document.createElement("div");
    marks.className = "marks";
    element.append(marks);
    host.append(element);
    if (number === 1) element.classList.add("pdf-active-page");
    await observe(element, canvas, pdfPage, viewport, number === 1);
    const content = await pdfPage.getTextContent();
    await new pdfjs.TextLayer({ textContentSource: content, container: textLayer, viewport }).render();
    const text = plainText(textLayer);
    // PDF.js represents line breaks as BR elements. Anchor text deliberately omits
    // those. Speech and pacing need spaces there to avoid joining adjacent words.
    const playbackText = pdfPlaybackText(textLayer);
    pages.push({ pageNumber: number, element, textLayer, viewport, text, playbackText: playbackText.replaceAll("\\n", " ") });
    slices.push({ page: number, section: "Page " + number, text,
      ...(playbackText !== text ? { playbackText } : {}) });

    if (!firstRenderReported) {
      firstRenderReported = true;
      emit({
        type: "perf",
        mark: "open-to-first-render",
        format: "pdf",
        durationMs: Math.max(0, perfNow() - openStartedAt),
        pageCount: pdf.numPages,
      });
    }
  }
  emit({ type: "corpus", slices });
  if (!pdfListenersBound) {
    pdfListenersBound = true;
    window.addEventListener("scroll", onPdfScroll, { passive: true });
  }
  if (startPage) gotoPdf(startPage);
  else emitPdfLocation(true);
}
let pdfFindMatches = [];
let pdfFindIndex = -1;
let pdfCurrentPage = 1;
let pdfAppearance = null;
function clearPdfFind() {
  for (const page of pages) {
    page.element.querySelectorAll(".find-mark").forEach((n) => n.remove());
  }
  pdfFindMatches = [];
  pdfFindIndex = -1;
}
function focusPdfFind(index) {
  if (!pdfFindMatches.length) return;
  pdfFindIndex = ((index % pdfFindMatches.length) + pdfFindMatches.length) % pdfFindMatches.length;
  pdfFindMatches.forEach((m, i) => {
    m.elements.forEach((el) => el.classList.toggle("active", i === pdfFindIndex));
  });
  const active = pdfFindMatches[pdfFindIndex];
  if (active) {
    showPdfSinglePage(active.pageNumber);
    const targetEl = active.elements[0] || pages[active.pageNumber - 1]?.element;
    if (targetEl) targetEl.scrollIntoView({ behavior: "smooth", block: "center" });
  }
  emit({ type: "find-result", query: active?.query || "", total: pdfFindMatches.length, active: pdfFindIndex + 1 });
}
function runPdfFind(query) {
  clearPdfFind();
  const needle = String(query || "").trim();
  if (!needle) {
    emit({ type: "find-result", query: "", total: 0, active: 0 });
    return;
  }
  const lower = needle.toLowerCase();
  for (const page of pages) {
    const hay = page.text.toLowerCase();
    let pos = 0;
    const host = page.element.querySelector(".marks");
    while (pos < hay.length) {
      const idx = hay.indexOf(lower, pos);
      if (idx < 0) break;
      const range = rangeFromIndexes(page.textLayer, idx, idx + needle.length);
      if (range && host) {
        const rects = Array.from(range.getClientRects()).filter((r) => r.width > 0 && r.height > 0);
        const els = rects.map((r) => {
          const el = document.createElement("div");
          el.className = "find-mark";
          placePdfMark(el, r, page);
          host.append(el);
          return el;
        });
        if (els.length) pdfFindMatches.push({ query: needle, pageNumber: page.pageNumber, elements: els });
      }
      pos = idx + Math.max(1, needle.length);
    }
  }
  if (pdfFindMatches.length > 0) focusPdfFind(0);
  else emit({ type: "find-result", query: needle, total: 0, active: 0 });
}
function showPdfSinglePage(pageNum) {
  const next = Math.max(1, Math.min(pages.length || 1, pageNum || 1));
  if (pdfCurrentPage === next) return;
  pages[pdfCurrentPage - 1]?.element.classList.remove("pdf-active-page");
  pdfCurrentPage = next;
  pages[next - 1]?.element.classList.add("pdf-active-page");
  paintVisibleMarks(next);
}
function applyPdfAppearance(app) {
  pdfAppearance = app;
  const theme = READING_THEMES[app.theme] || READING_THEMES.original;
  document.documentElement.style.background = theme.canvas;
  document.body.style.background = theme.canvas;
  help.setColors({ background: theme.canvas, ink: theme.ink, dark: theme.isDark });
  const isSingle = app.pdfLayout === "single";
  document.body.classList.toggle("pdf-single", isSingle);
  const zoom = typeof app.pdfZoom === "number" ? Math.max(0.75, Math.min(2.5, app.pdfZoom)) : 1.0;
  const host = document.getElementById("pages");
  if (host) {
    host.style.transformOrigin = "top center";
    host.style.transform = zoom === 1 ? "" : "scale(" + zoom + ")";
  }
  if (isSingle) showPdfSinglePage(lastEmittedPdfPage || pdfCurrentPage || 1);
  else paintVisibleMarks();
}
function applyPdfRotations(rotations) {
  help.close();
  for (const page of pages) {
    const deg = rotations && typeof rotations[String(page.pageNumber)] === "number" ? rotations[String(page.pageNumber)] : 0;
    page.rotation = deg;
    page.element.style.transform = deg ? "rotate(" + deg + "deg)" : "";
    page.element.style.marginTop = deg === 90 || deg === 270 ? "32px" : "";
    page.element.style.marginBottom = deg === 90 || deg === 270 ? "48px" : "16px";
  }
}
window.__hostMessage = async (raw) => {
  const message = JSON.parse(raw);
  try {
    if (message.type === "open-pdf") { stopPacer(false); await openPdf(message.base64, message.workerSource, message.page); }
    else if (message.type === "help") help.show(message.view, message.saved);
    else if (message.type === "glow") help.glow(message.id);
    else if (message.type === "hide-echoes") hideEchoes(message.hidden);
    else if (message.type === "restore") message.highlights.forEach(restoreHighlight);
    else if (message.type === "paint") paint(message.highlight);
    else if (message.type === "remove") removeHighlight(message.id);
    else if (message.type === "locate") emit(locate(Object.assign({ reason: "request" }, message)));
    else if (message.type === "select-quote") selectQuotePdf(message);
    else if (message.type === "goto" && message.page) {
      showPdfSinglePage(message.page);
      gotoPdf(message.page);
    }
    else if (message.type === "set-room") setRoom(message);
    else if (message.type === "set-appearance") applyPdfAppearance(message.appearance);
    else if (message.type === "set-rotations") applyPdfRotations(message.rotations || {});
    else if (message.type === "find") runPdfFind(message.query);
    else if (message.type === "find-step") focusPdfFind(pdfFindIndex + (message.direction === "prev" ? -1 : 1));
    else if (message.type === "find-clear") clearPdfFind();
    else if (message.type === "tts-follow") {
      const page = pages[message.page - 1];
      if (page) {
        focusPdfPassage(page);
        paintPassage(page.textLayer, message, null, false, page.element, revealPassage);
      }
    }
    else if (message.type === "tts-explain") {
      const page = pages[message.page - 1];
      const range = page && playbackRange(page.textLayer, message.start, message.end);
      if (!range) return;
      focusPdfPassage(page);
      revealPassage(range.getBoundingClientRect());
      help.explain(flowOf(page), range);
    }
    else if (message.type === "reveal") {
      const page = pages[message.page - 1];
      const range = page && playbackRange(page.textLayer, message.start, message.end);
      if (!range) return;
      showPdfSinglePage(message.page);
      revealPassage(range.getBoundingClientRect());
      help.point(flowOf(page), range);
      emitPdfLocation(true);
    }
    else if (message.type === "cover") await drawPdfCover().catch(() => {});
    else if (message.type === "tts-stop") clearPassage();
    else handlePacerMessage(message);
  } catch (error) {
    emit({ type: "error", message: String(error && error.message || error) });
  }
};
emit({ type: "ready", format: "pdf" });
</script>
</body>
</html>`;
}

export function epubViewerHtml(): string {
  return `<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<style>
  html, body, foliate-view { margin: 0; height: 100%; -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; }
  /* The page number has the line under the text. */
  foliate-view { display: block; position: absolute; top: calc(var(--room-top, 0px) + var(--room-start, 0px)); bottom: calc(var(--room-bottom, 0px) + 42px); height: auto; width: 100%; --overlayer-highlight-opacity: 0.38; }
  /* A turned page does not scroll. When a card is taller than the room left on it, the whole leaf does. */
  #stage { position: fixed; inset: 0; overflow: hidden auto; overscroll-behavior: contain; scrollbar-width: none; }
  #leaf { position: relative; height: 100%; }
</style>
</head>
<body>
<div id="stage"><div id="leaf"></div><div id="tail"></div></div>
<script type="module">
import "./foliate-js/view.js";
import { Overlayer } from "./foliate-js/overlayer.js";
${SHARED_VIEWER_SCRIPT}
const view = document.createElement("foliate-view");
const stage = document.getElementById("stage");
const leaf = document.getElementById("leaf");
leaf.append(view);
const highlights = new Map();
let sections = [];
let epubRelocateBound = false;
let epubAppearance = null;
let epubBackground = "";
let epubFindResults = [];
let epubFindIndex = -1;
const epubLoadedDocs = new Set();

function applyEpubCssToDoc(doc) {
  if (!doc || !doc.head || !epubAppearance) return;
  let style = doc.getElementById("__reader-appearance");
  if (!style) {
    style = doc.createElement("style");
    style.id = "__reader-appearance";
    doc.head.append(style);
  }
  const theme = READING_THEMES[epubAppearance.theme] || READING_THEMES.original;
  const font = FONT_STACKS[epubAppearance.font];
  const scale = typeof epubAppearance.fontScale === "number" ? epubAppearance.fontScale : 1.0;
  const lh = LINE_HEIGHTS[epubAppearance.lineSpacing] || LINE_HEIGHTS.comfortable;
  const margin = MARGINS_PX[epubAppearance.margins] || MARGINS_PX.normal;
  const align = epubAppearance.justify ? "justify" : "left";
  style.textContent =
    "html, body { background: " + theme.background + " !important; color: " + theme.ink + " !important; " +
    (font ? "font-family: " + font + " !important; " : "font-family: " + READING_SERIF + "; ") +
    "line-height: " + lh + " !important; } " +
    // Foliate paints the space around the text itself, and takes this color for it.
    "html { --theme-bg-color: " + theme.background + "; font-size: " + Math.round(scale * 118.75) + "% !important; } " +
    "body { font-size: 1rem !important; margin-inline: 0 !important; " +
    "padding-inline: " + margin + "px !important; " +
    "text-align: " + align + " !important; } " +
    "a { color: " + theme.link + " !important; } " +
    "pre, code { background: " + theme.codeBg + " !important; } " +
    ":where(h1,h2) { font-weight: 400; line-height: 1.15; letter-spacing: -.03em; text-align: center; }";
}

function applyEpubAppearance(app) {
  epubAppearance = app;
  const theme = READING_THEMES[app.theme] || READING_THEMES.original;
  const repaint = view.renderer?.render && epubBackground !== theme.background;
  epubBackground = theme.background;
  document.documentElement.style.setProperty("--reader-note", theme.isDark ? NOTE_LINE.dark : NOTE_LINE.light);
  help.setColors({ background: theme.background, ink: theme.ink, dark: theme.isDark });
  document.documentElement.style.background = theme.background;
  document.body.style.background = theme.background;
  for (const doc of epubLoadedDocs) applyEpubCssToDoc(doc);
  if (repaint) view.renderer.render();
}

async function runEpubFind(query) {
  const needle = String(query || "").trim();
  epubFindResults = [];
  epubFindIndex = -1;
  if (!needle) {
    emit({ type: "find-result", query: "", total: 0, active: 0 });
    return;
  }
  const docs = sections.length ? sections : await sectionDocs();
  const lower = needle.toLowerCase();
  for (const item of docs) {
    const hay = item.text.toLowerCase();
    let pos = 0;
    while (pos < hay.length) {
      const idx = hay.indexOf(lower, pos);
      if (idx < 0) break;
      const range = rangeFromIndexes(item.doc.body, idx, idx + needle.length);
      const cfi = range ? view.getCFI(item.index, range) : undefined;
      if (cfi) epubFindResults.push({ query: needle, cfi });
      pos = idx + Math.max(1, needle.length);
    }
  }
  if (epubFindResults.length > 0) await stepEpubFind(0);
  else emit({ type: "find-result", query: needle, total: 0, active: 0 });
}

async function stepEpubFind(nextIndex) {
  if (!epubFindResults.length) return;
  epubFindIndex = ((nextIndex % epubFindResults.length) + epubFindResults.length) % epubFindResults.length;
  const hit = epubFindResults[epubFindIndex];
  if (hit && hit.cfi && typeof view.goTo === "function") {
    try { await view.goTo(hit.cfi); } catch (e) {}
  }
  emit({ type: "find-result", query: hit ? hit.query : "", total: epubFindResults.length, active: epubFindIndex + 1 });
}
let liveEpubDoc = null;
let liveEpubIndex = 0;
const epubPacer = {
  finished: false,
  active: false,
  playing: false,
  wpm: 320,
  spotlight: true,
  rampEnabled: false,
  rampTargetWpm: 450,
  elapsedSec: 0,
  lastTickMs: 0,
  timer: 0,
  sentences: [],
  sentenceIndex: 0,
  wordIndex: 0,
  doc: null,
  sectionIndex: 0,
};
function emitEpubPacerState() {
  const eff = pacerEffectiveWpm(epubPacer.wpm, epubPacer.elapsedSec, epubPacer.rampEnabled, epubPacer.rampTargetWpm);
  emit({
    type: "pacer-state",
    active: epubPacer.active,
    playing: epubPacer.playing,
    wpm: epubPacer.wpm,
    effectiveWpm: eff,
    spotlight: epubPacer.spotlight,
    rampEnabled: epubPacer.rampEnabled,
    sentenceIndex: epubPacer.sentenceIndex,
    sentenceCount: epubPacer.sentences.length,
  });
}
// The text that can be seen, without its margins. On a wide window the pages before and after it lie within the window too.
function epubColumn() {
  const { left, width } = view.getBoundingClientRect();
  const size = view.renderer?.size || width;
  const margin = size * (0.07 / 0.93) / 2 + (MARGINS_PX[epubAppearance?.margins] || MARGINS_PX.normal);
  const middle = left + width / 2;
  return { left: middle - size / 2 + margin, right: middle + size / 2 - margin };
}
// A wide window shows one page and leaves room beside it. Two pages would leave none.
function fitEpubColumns() {
  const count = window.innerWidth >= ReaderHelp.WIDE ? "1" : "2";
  if (view.renderer && view.renderer.getAttribute("max-column-count") !== count) view.renderer.setAttribute("max-column-count", count);
}
window.addEventListener("resize", fitEpubColumns);
function revealEpub(rect, range, frame) {
  if (!rect) return;
  // Foliate can lay out an entire chapter in an iframe wider than the screen.
  const x = frame?.left || 0;
  const y = frame?.top || 0;
  const column = epubColumn();
  if (x + rect.right <= column.left || x + rect.left >= column.right ||
      y + rect.top < 0 || y + rect.bottom > window.innerHeight) {
    if (view.renderer?.scrollToAnchor) {
      view.renderer.scrollToAnchor(range, false).catch(() => {});
    } else {
      const cfi = view.getCFI(liveEpubIndex, range);
      if (cfi) view.goTo(cfi).catch(() => {});
    }
  }
}
function paintEpubPacer() {
  const item = epubPacer.sentences[epubPacer.sentenceIndex];
  if (!epubPacer.active || !item || !epubPacer.doc) return;
  paintPassage(epubPacer.doc.body, item, item.words[epubPacer.wordIndex], epubPacer.spotlight, null, revealEpub);
}
function loadEpubPacerDoc(doc, index) {
  if (!doc || !doc.body) return false;
  clearPassage();
  epubPacer.finished = false;
  epubPacer.doc = doc;
  epubPacer.sectionIndex = index;
  const text = plainText(doc.body);
  epubPacer.sentences = splitPacerSentences(text);
  epubPacer.sentenceIndex = 0;
  epubPacer.wordIndex = 0;
  return epubPacer.sentences.length > 0;
}
function scheduleEpubPacerTick() {
  if (epubPacer.timer) { clearTimeout(epubPacer.timer); epubPacer.timer = 0; }
  if (!epubPacer.active || !epubPacer.playing) return;
  const item = epubPacer.sentences[epubPacer.sentenceIndex];
  if (!item) {
    epubPacer.playing = false;
    emitEpubPacerState();
    return;
  }
  const word = item.words[epubPacer.wordIndex];
  const now = perfNow();
  if (epubPacer.lastTickMs > 0) {
    epubPacer.elapsedSec += Math.max(0, (now - epubPacer.lastTickMs) / 1000);
  }
  epubPacer.lastTickMs = now;
  const effWpm = pacerEffectiveWpm(epubPacer.wpm, epubPacer.elapsedSec, epubPacer.rampEnabled, epubPacer.rampTargetWpm);
  const delay = word
    ? pacerWordDwellMs(word.word, word.trailing, epubPacer.wordIndex === item.words.length - 1, effWpm)
    : 220;
  epubPacer.timer = setTimeout(() => {
    epubPacer.timer = 0;
    if (!epubPacer.active || !epubPacer.playing) return;
    if (epubPacer.wordIndex + 1 < item.words.length) {
      epubPacer.wordIndex += 1;
      paintEpubPacer();
    } else if (epubPacer.sentenceIndex + 1 < epubPacer.sentences.length) {
      epubPacer.sentenceIndex += 1;
      epubPacer.wordIndex = 0;
      paintEpubPacer();
      emitEpubPacerState();
    } else {
      const next = sections.find((s) => s.index > epubPacer.sectionIndex && s.text.trim());
      if (next) {
        // The load handler owns the next timer. A pause or stop while loading
        // must not be undone when the new section arrives.
        const previous = epubPacer.doc;
        view.goTo(next.index).catch(() => {}).then(() => {
          if (epubPacer.doc === previous && epubPacer.playing && !epubPacer.timer) pauseEpubPacer();
        });
      } else {
        epubPacer.finished = true;
        pauseEpubPacer();
      }
      return;
    }
    scheduleEpubPacerTick();
  }, delay);
}
function startEpubPacer(config) {
  stopEpubPacer(false);
  epubPacer.wpm = clampPacerWpm(config.wpm);
  epubPacer.spotlight = Boolean(config.spotlight);
  epubPacer.rampEnabled = Boolean(config.rampEnabled);
  epubPacer.rampTargetWpm = clampPacerWpm(config.rampTargetWpm);
  epubPacer.elapsedSec = 0;
  epubPacer.lastTickMs = perfNow();
  if (!loadEpubPacerDoc(liveEpubDoc, liveEpubIndex)) {
    emitEpubPacerState();
    return;
  }
  epubPacer.active = true;
  epubPacer.playing = true;
  paintEpubPacer();
  emitEpubPacerState();
  scheduleEpubPacerTick();
}
function pauseEpubPacer() {
  if (!epubPacer.active) return;
  if (epubPacer.timer) { clearTimeout(epubPacer.timer); epubPacer.timer = 0; }
  epubPacer.playing = false;
  epubPacer.lastTickMs = 0;
  emitEpubPacerState();
}
function resumeEpubPacer() {
  if (!epubPacer.active) return;
  if ((epubPacer.finished || !epubPacer.sentences.length) && !loadEpubPacerDoc(liveEpubDoc, liveEpubIndex)) return;
  epubPacer.playing = true;
  epubPacer.lastTickMs = perfNow();
  paintEpubPacer();
  emitEpubPacerState();
  scheduleEpubPacerTick();
}
function stopEpubPacer(shouldEmit) {
  if (epubPacer.timer) { clearTimeout(epubPacer.timer); epubPacer.timer = 0; }
  epubPacer.finished = false;
  epubPacer.active = false;
  epubPacer.playing = false;
  epubPacer.sentences = [];
  epubPacer.sentenceIndex = 0;
  epubPacer.wordIndex = 0;
  epubPacer.elapsedSec = 0;
  epubPacer.lastTickMs = 0;
  clearPassage();
  epubPacer.doc = null;
  if (shouldEmit !== false) emitEpubPacerState();
}
function stepEpubPacer(delta) {
  if (!epubPacer.active || !epubPacer.sentences.length) return;
  if (epubPacer.timer) { clearTimeout(epubPacer.timer); epubPacer.timer = 0; }
  epubPacer.finished = false;
  epubPacer.sentenceIndex = Math.min(epubPacer.sentences.length - 1, Math.max(0, epubPacer.sentenceIndex + delta));
  epubPacer.wordIndex = 0;
  paintEpubPacer();
  emitEpubPacerState();
  if (epubPacer.playing) scheduleEpubPacerTick();
}
function configureEpubPacer(config) {
  const prevWpm = epubPacer.wpm;
  epubPacer.wpm = clampPacerWpm(config.wpm);
  epubPacer.spotlight = Boolean(config.spotlight);
  epubPacer.rampEnabled = Boolean(config.rampEnabled);
  epubPacer.rampTargetWpm = clampPacerWpm(config.rampTargetWpm);
  if (epubPacer.wpm !== prevWpm || !epubPacer.rampEnabled) {
    epubPacer.elapsedSec = 0;
    epubPacer.lastTickMs = epubPacer.playing ? perfNow() : 0;
  }
  if (epubPacer.active) {
    paintEpubPacer();
    emitEpubPacerState();
    if (epubPacer.playing) scheduleEpubPacerTick();
  }
}
function epubCfiSpineIndex(cfi) {
  const match = /epubcfi\\(\\/6\\/(\\d+)/.exec(cfi || "");
  if (!match) return null;
  const step = Number(match[1]);
  if (!Number.isFinite(step) || step < 2 || step % 2 !== 0) return null;
  return step / 2 - 1;
}
async function epubCfiResolves(cfi) {
  if (!cfi) return false;
  const spineCount = view.book && view.book.sections ? view.book.sections.length : 0;
  const index = epubCfiSpineIndex(cfi);
  if (index === null || index < 0 || index >= spineCount) return false;
  try {
    if (typeof view.resolveNavigation !== "function") return true;
    const resolved = await view.resolveNavigation(cfi);
    if (!resolved || typeof resolved.index !== "number") return false;
    if (resolved.index < 0 || resolved.index >= spineCount) return false;
    const item = sections.find((entry) => entry.index === resolved.index);
    if (typeof resolved.anchor === "function") {
      if (!item || !item.doc) return true;
      const range = resolved.anchor(item.doc);
      return !!(range && !range.collapsed);
    }
    return !!resolved.anchor;
  } catch (error) {
    return false;
  }
}
// Foliate keeps one drawing per place, so a highlight and a note on the same words share it.
const painted = new Map();
function sharing(cfi) {
  return Array.from(highlights.values()).filter((item) => item.cfi === cfi);
}
async function paint(highlight) {
  const previous = highlights.get(highlight.id);
  highlights.set(highlight.id, highlight);
  if (previous && previous.cfi && previous.cfi !== highlight.cfi) await repaintPlace(previous.cfi);
  if (!highlight.cfi) return false;
  if (!(await epubCfiResolves(highlight.cfi))) return false;
  return repaintPlace(highlight.cfi);
}
async function repaintPlace(cfi) {
  try {
    if (sharing(cfi).length) return !!(await view.addAnnotation({ value: cfi }));
    painted.delete(cfi);
    await view.deleteAnnotation({ value: cfi });
  } catch (error) {
    /* The chapter it was in may be gone. */
  }
  return false;
}
async function restoreHighlight(highlight) {
  highlights.set(highlight.id, highlight);
  const hintOk = highlight.cfi ? await epubCfiResolves(highlight.cfi) : false;
  if (hintOk) {
    await paint(highlight);
    return;
  }
  const located = await locate(Object.assign({ reason: "restore" }, highlight));
  if (located.found && located.cfi) {
    const updated = Object.assign({}, highlight, {
      cfi: located.cfi,
      section: located.section,
      prefix: located.prefix,
      suffix: located.suffix,
    });
    await paint(updated);
    emit(located);
  } else if (highlight.cfi) {
    await paint(highlight);
  }
}
view.addEventListener("draw-annotation", (event) => {
  const { annotation, doc, range } = event.detail;
  painted.set(annotation.value, { doc, range });
  event.detail.draw((rects) => {
    const group = document.createElementNS("http://www.w3.org/2000/svg", "g");
    let line = false;
    for (const item of sharing(annotation.value)) {
      if (inMargin(item)) {
        const [spot] = markRects(item, rects);
        if (!spot) continue;
        const shape = document.createElementNS("http://www.w3.org/2000/svg", "rect");
        const inset = item.look === "dot" ? 0 : 1;
        for (const [name, value] of Object.entries({
          x: spot.left + inset, y: spot.top + inset, width: spot.width - 2 * inset, height: spot.height - 2 * inset,
          rx: inset ? 2 : spot.width / 2, fill: inset ? "none" : "var(--reader-note)",
          stroke: inset ? "var(--reader-echo, var(--reader-note))" : "none", "stroke-width": 2 * inset,
        })) shape.setAttribute(name, value);
        group.append(shape);
        continue;
      }
      if (item.look !== "note") group.append(Overlayer.highlight(rects, { color: item.hex }));
      line ||= item.look === "note" || item.hasNote;
    }
    if (line) group.append(Overlayer.underline(rects, { color: "var(--reader-note)" }));
    return group;
  });
});
view.addEventListener("create-overlay", () => {
  for (const highlight of highlights.values()) paint(highlight);
});
// A chapter's text runs its paragraphs together, or breaks lines in the middle of a sentence.
function blockStarts(root) {
  const starts = [];
  const walker = root.ownerDocument.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
  let node, last, offset = 0;
  while ((node = walker.nextNode())) {
    if (node.localName === "br") last = null;
    if (node.nodeType !== 3) continue;
    const block = node.data.trim() && node.parentElement.closest("p,h1,h2,h3,h4,h5,h6,li,dt,dd,td,th,pre,blockquote,figcaption,caption,div,section,article,aside,header,footer,body");
    if (block && block !== last) starts.push(offset);
    last = block || last;
    offset += node.length;
  }
  return starts;
}
async function sectionDocs() {
  const docs = [];
  for (let index = 0; index < view.book.sections.length; index += 1) {
    const section = view.book.sections[index];
    if (section.linear === "no") continue;
    const doc = await section.createDocument();
    const text = plainText(doc.body);
    docs.push({ index, doc, text, section: epubSectionLabel(section.id, index, doc) });
  }
  return docs;
}
async function locate(request) {
  const docs = sections.length ? sections : await sectionDocs();
  for (const item of docs) {
    const span = findQuoteSpan(item.text, request.quote, request.prefix, request.suffix);
    if (!span) continue;
    const range = rangeFromIndexes(item.doc.body, span.start, span.end);
    const cfi = range ? view.getCFI(item.index, range) : undefined;
    const before = item.text.slice(0, span.start);
    const after = item.text.slice(span.end);
    return {
      type: "located",
      id: request.id,
      found: true,
      cfi,
      section: item.section,
      prefix: lastGraphemes(before, 80),
      suffix: firstGraphemes(after, 80),
      rects: [],
      reason: request.reason || "request",
    };
  }
  return { type: "located", id: request.id, found: false, prefix: request.prefix, suffix: request.suffix, rects: [], reason: request.reason || "request" };
}
const epubFlows = new WeakMap();
function epubFlow(doc) {
  if (!epubFlows.has(doc)) epubFlows.set(doc, new ReaderHelp.Flow(doc.body));
  return epubFlows.get(doc);
}
// The bottom of the text on this page. The rest is margin.
function pageFloor(doc) {
  return doc.defaultView.frameElement.getBoundingClientRect().bottom;
}
function frameTop(doc) {
  return doc.defaultView.frameElement.getBoundingClientRect().top;
}
let leafHeight = 0;
let leafWidth = 0;
const help = new ReaderHelp.Help({
  parent: leaf,
  scroller: stage,
  covered: () => room,
  column: epubColumn,
  aside(distance) {
    view.style.left = distance ? -distance + "px" : "";
  },
  paged: true,
  floor: () => (liveEpubDoc ? pageFloor(liveEpubDoc) : window.innerHeight),
  flowAt(element) {
    return element.ownerDocument === document ? null : epubFlow(element.ownerDocument);
  },
  place({ flow, start, end }) {
    const index = liveEpubIndex;
    const known = sections.find((item) => item.index === index);
    return {
      cfi: view.getCFI(index, flow.range(start, end)), spineIndex: index, offset: flow.toPlain(start), rects: [],
      section: known ? known.section : epubSectionLabel("", index, flow.document),
    };
  },
  find(id) {
    const item = highlights.get(id);
    if (!item || !liveEpubDoc) return null;
    const flow = epubFlow(liveEpubDoc);
    const span = findQuoteSpan(flow.plain, item.quote, item.prefix, item.suffix);
    return span && { flow, start: flow.fromPlain(span.start), end: flow.fromPlain(span.end, true) };
  },
  search: () => null, // Turning to another page would leave the help behind.
  open(flow, index, last) {
    const line = flow.lines(Math.max(0, index - 1), index).pop();
    if (!line) return null;
    const frame = flow.document.defaultView.frameElement.getBoundingClientRect();
    const from = line.bottom - frame.top;
    indexedRoot = null;
    // Under the last line of a page there is nothing to move.
    if (frame.bottom - line.bottom < 48) return { top: () => from + frameTop(flow.document), set() {}, remove() {} };
    // Parting the first line of a page from its paragraph would send it back a page.
    if (line.top - frame.top < 12 && flow.lines(flow.paragraphAt(index - 1).start, index).length < 2) return null;
    const gap = ReaderHelp.openProse(flow, index, last);
    return gap && {
      top: gap.top,
      remove: gap.remove,
      // An opening taller than the page would carry over to the next one.
      set: (height) => gap.set(Math.max(0, Math.min(height, pageFloor(flow.document) - gap.top() - 1))),
    };
  },
  steady({ flow, start, end }) {
    const range = flow.range(Math.max(start, end - 1), end);
    if (range && !flow.document.querySelector("reader-gap")) view.renderer.scrollToAnchor(range, false).catch(() => {});
  },
  moved() {
    indexedRoot = null;
    for (const content of view.renderer.getContents()) content.overlayer?.redraw();
  },
  closed: () => emitEpubLocation(),
  // A keyboard makes the window shorter. The page keeps its size, so no line moves while someone writes.
  extend(bottom) {
    if (!bottom) leafHeight = 0;
    else if (!leafHeight || leafWidth !== window.innerWidth) {
      leafHeight = window.innerHeight;
      leafWidth = window.innerWidth;
    }
    leaf.style.height = leafHeight ? leafHeight + "px" : "";
    // An iPhone lays the keyboard over the window instead, so the page needs that much more to move up.
    const covered = leafHeight && window.innerHeight - (window.visualViewport?.height ?? window.innerHeight);
    document.getElementById("tail").style.height = Math.max(0, leafHeight && bottom + 14 - leafHeight) + covered + "px";
  },
  turn(direction) {
    emit({ type: "moved" });
    if (direction > 0) view.goRight();
    else view.goLeft();
  },
  tap(x, y, target, doc) {
    if (target?.closest?.("a[href], button, input, select, summary, audio, video")) return;
    const marks = [];
    for (const [cfi, place] of painted) {
      if (place.doc !== doc) continue;
      for (const item of sharing(cfi)) {
        for (const box of markRects(item, place.range.getClientRects())) marks.push({ id: item.id, box, margin: inMargin(item) });
      }
    }
    const found = markAt(marks, x, y);
    emit(found ? { type: "open-highlight", id: found } : { type: "tap-center" });
  },
  emit,
});
help.watch(document);
view.addEventListener("load", (event) => {
  const { doc, index } = event.detail;
  help.close();
  epubLoadedDocs.add(doc);
  applyEpubCssToDoc(doc);
  liveEpubDoc = doc;
  liveEpubIndex = index;
  if (epubPacer.active) {
    loadEpubPacerDoc(doc, index);
    paintEpubPacer();
    scheduleEpubPacerTick();
    emitEpubPacerState();
  }
  help.watch(doc);
});
function epubPlace() {
  const seen = view.lastLocation?.range;
  if (!seen || seen.startContainer.ownerDocument !== liveEpubDoc) return null;
  const before = liveEpubDoc.createRange();
  before.setStart(liveEpubDoc.body, 0);
  before.setEnd(seen.startContainer, seen.startOffset);
  return { spineIndex: liveEpubIndex, offset: before.toString().length };
}
async function drawEpubCover() {
  const file = await view.book.getCover?.();
  if (!file) return;
  const image = new Image();
  image.src = URL.createObjectURL(file);
  try {
    await image.decode();
    const canvas = document.createElement("canvas");
    canvas.width = COVER_WIDTH;
    canvas.height = Math.round(COVER_WIDTH * image.naturalHeight / image.naturalWidth);
    canvas.getContext("2d").drawImage(image, 0, 0, canvas.width, canvas.height);
    emitCover(canvas);
  } finally {
    URL.revokeObjectURL(image.src);
  }
}
function emitEpubLocation(detail) {
  if (help.active) {
    help.refresh();
    return; // The page is open, so its places are not the book's.
  }
  restAt(epubPlace);
  const location = detail || view.lastLocation || {};
  const fraction = typeof location.fraction === "number"
    ? location.fraction
    : (location.section && location.section.current && location.section.total
      ? location.section.current / location.section.total
      : undefined);
  emit({
    type: "location",
    format: "epub",
    cfi: location.cfi,
    section: location.tocItem && location.tocItem.label,
    progression: fraction,
  });
}
// Help on a saved note waits until the page it is on has opened.
let arriving = Promise.resolve();
async function gotoEpub(cfi) {
  if (!cfi || typeof view.goTo !== "function") return;
  await view.goTo(cfi);
}
async function selectQuoteEpub(request) {
  const quote = typeof request.quote === "string" ? request.quote.trim() : "";
  if (!quote) return;
  const prefix = typeof request.prefix === "string" ? request.prefix : "";
  const suffix = typeof request.suffix === "string" ? request.suffix : "";
  const target = Number.isInteger(request.occurrence) && request.occurrence > 0 ? request.occurrence : 1;
  const docs = sections.length ? sections : await sectionDocs();
  let seen = 0;
  for (const item of docs) {
    const matches = findQuoteOccurrences(item.text, quote, prefix, suffix);
    if (seen + matches.length < target) {
      seen += matches.length;
      continue;
    }
    const index = matches[target - seen - 1];
    const range = rangeFromIndexes(item.doc.body, index, index + quote.length);
    const cfi = range ? view.getCFI(item.index, range) : undefined;
    if (cfi) await view.goTo(cfi).catch(() => {}); // A fixed page may refuse.
    if (liveEpubDoc && liveEpubIndex === item.index) {
      const flow = epubFlow(liveEpubDoc);
      help.select({ flow, start: flow.fromPlain(index), end: flow.fromPlain(index + quote.length, true) });
      return;
    }
    break;
  }
  emit({ type: "error", message: "select-quote: quote not found" });
}
async function openEpub(base64, startCfi) {
  const openStartedAt = perfNow();
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index);
  const file = new File([bytes], "book.epub", { type: "application/epub+zip" });
  await view.open(file);
  view.renderer.setAttribute("margin", "16px");
  fitEpubColumns();
  if (!epubRelocateBound) {
    epubRelocateBound = true;
    view.addEventListener("relocate", (event) => emitEpubLocation(event.detail));
  }
  await view.init({ lastLocation: startCfi, showTextStart: !startCfi });
  emit({
    type: "perf",
    mark: "open-to-first-render",
    format: "epub",
    durationMs: Math.max(0, perfNow() - openStartedAt),
    sectionCount: view.book && view.book.sections ? view.book.sections.length : undefined,
  });
  sections = await sectionDocs();
  // Emit EPUB Table of Contents
  try {
    const rawToc = view.book && Array.isArray(view.book.toc) ? view.book.toc : [];
    const tocItems = [];
    let counter = 0;
    function walkToc(nodes, level) {
      for (const node of nodes) {
        tocItems.push({
          id: "epub-toc-" + (counter++),
          label: String(node.label || "Untitled").trim(),
          level,
          href: typeof node.href === "string" ? node.href : undefined,
        });
        if (Array.isArray(node.subitems) && node.subitems.length > 0) {
          walkToc(node.subitems, Math.min(level + 1, 4));
        }
      }
    }
    walkToc(rawToc, 1);
    if (tocItems.length > 0) emit({ type: "toc", items: tocItems });
  } catch (e) {}
  emit({
    type: "corpus",
    slices: sections.map((item) => ({ spineIndex: item.index, section: item.section, text: item.text, blocks: blockStarts(item.doc.body) })),
  });
}
window.__hostMessage = async (raw) => {
  const message = JSON.parse(raw);
  try {
    // These move the page or lay it out again.
    if (/^(goto|select-quote|find|find-step|set-appearance)$/.test(message.type)) help.dismiss();
    if (message.type === "open-epub") { stopEpubPacer(false); await openEpub(message.base64, message.cfi); }
    else if (message.type === "help") {
      await arriving.catch(() => {});
      help.show(message.view, message.saved);
    }
    else if (message.type === "glow") {
      await arriving.catch(() => {});
      help.glow(message.id);
    }
    else if (message.type === "hide-echoes") hideEchoes(message.hidden);
    else if (message.type === "restore") {
      for (const highlight of message.highlights) await restoreHighlight(highlight);
    }
    else if (message.type === "paint") await paint(message.highlight);
    else if (message.type === "remove") {
      const current = highlights.get(message.id);
      highlights.delete(message.id);
      if (current && current.cfi) await repaintPlace(current.cfi);
    }
    else if (message.type === "locate") emit(await locate(Object.assign({ reason: "request" }, message)));
    else if (message.type === "select-quote") await selectQuoteEpub(message);
    else if (message.type === "goto" && message.cfi) await (arriving = gotoEpub(message.cfi));
    else if (message.type === "goto" && message.href) await gotoEpub(message.href);
    else if (message.type === "set-room") setRoom(message);
    else if (message.type === "set-appearance") applyEpubAppearance(message.appearance);
    else if (message.type === "find") await runEpubFind(message.query);
    else if (message.type === "find-step") await stepEpubFind(epubFindIndex + (message.direction === "prev" ? -1 : 1));
    else if (message.type === "find-clear") {
      epubFindResults = [];
      epubFindIndex = -1;
      emit({ type: "find-result", query: "", total: 0, active: 0 });
    }
    else if (message.type === "tts-follow") {
      const generation = ++followGeneration;
      if (message.spineIndex !== liveEpubIndex) await view.goTo(message.spineIndex);
      if (generation === followGeneration && liveEpubDoc && liveEpubIndex === message.spineIndex) {
        paintPassage(liveEpubDoc.body, message, null, false, null, revealEpub);
      }
    }
    else if (message.type === "tts-explain") {
      if (message.spineIndex !== liveEpubIndex) await view.goTo(message.spineIndex);
      const range = liveEpubDoc && playbackRange(liveEpubDoc.body, message.start, message.end);
      if (!range) return;
      await view.renderer.scrollToAnchor(range, false);
      help.explain(epubFlow(liveEpubDoc), range);
    }
    else if (message.type === "reveal") {
      if (message.spineIndex !== liveEpubIndex) await view.goTo(message.spineIndex);
      const range = liveEpubDoc && playbackRange(liveEpubDoc.body, message.start, message.end);
      if (!range) return;
      await view.renderer.scrollToAnchor(range, false);
      help.point(epubFlow(liveEpubDoc), range);
    }
    else if (message.type === "cover") await drawEpubCover().catch(() => {});
    else if (message.type === "tts-stop") clearPassage();
    else if (message.type === "pacer-start") startEpubPacer(message);
    else if (message.type === "pacer-pause") pauseEpubPacer();
    else if (message.type === "pacer-resume") resumeEpubPacer();
    else if (message.type === "pacer-stop") stopEpubPacer(true);
    else if (message.type === "pacer-step") stepEpubPacer(message.delta);
    else if (message.type === "pacer-config") configureEpubPacer(message);
  } catch (error) {
    emit({ type: "error", message: String(error && error.message || error) });
  }
};
emit({ type: "ready", format: "epub" });
</script>
</body>
</html>`;
}

export function markdownViewerHtml(): string {
  return buildMarkdownViewer(SHARED_VIEWER_SCRIPT);
}
