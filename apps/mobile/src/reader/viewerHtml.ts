const shared = `
const OPACITY = 0.38;
function emit(message) {
  const raw = JSON.stringify(message);
  if (window.ReactNativeWebView) window.ReactNativeWebView.postMessage(raw);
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
function pointIndex(root, target, offset) {
  let count = 0;
  const walker = root.ownerDocument.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let node;
  while ((node = walker.nextNode())) {
    if (node === target) return count + offset;
    count += (node.nodeValue || "").length;
  }
  return count;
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
  return start === null ? null : { start, end: start + needle.length, needle };
}
function isWordChar(ch) {
  return /[0-9A-Za-z]/.test(ch) || ch === "'" || ch === "\\u2019" || ch === "-";
}
function wordRangeAt(doc, x, y) {
  const caret = doc.caretRangeFromPoint ? doc.caretRangeFromPoint(x, y) : null;
  if (!caret || !caret.startContainer || caret.startContainer.nodeType !== 3) return null;
  const text = caret.startContainer.nodeValue || "";
  let index = Math.min(caret.startOffset, Math.max(text.length - 1, 0));
  if (!isWordChar(text.charAt(index))) return null;
  let start = index;
  let end = index + 1;
  while (start > 0 && isWordChar(text.charAt(start - 1))) start -= 1;
  while (end < text.length && isWordChar(text.charAt(end))) end += 1;
  const range = doc.createRange();
  range.setStart(caret.startContainer, start);
  range.setEnd(caret.startContainer, end);
  return range;
}
function suppressNativeSelection(doc) {
  if (!doc || doc.__readerNoSelect) return;
  doc.__readerNoSelect = true;
  const style = doc.createElement("style");
  style.textContent = "html,body,body *{-webkit-user-select:none !important;user-select:none !important;-webkit-touch-callout:none !important;}";
  (doc.head || doc.documentElement).appendChild(style);
  doc.addEventListener("contextmenu", (event) => event.preventDefault());
  doc.addEventListener("selectstart", (event) => event.preventDefault());
}
function highlightIdAtPoint(x, y) {
  const marks = document.querySelectorAll(".mark[data-id]");
  for (const mark of marks) {
    const box = mark.getBoundingClientRect();
    if (x >= box.left && x <= box.right && y >= box.top && y <= box.bottom) return mark.dataset.id;
  }
  return null;
}
function looksLikePath(value) {
  return /\/|\.(x?html?|xml)$/i.test(value);
}
function epubSectionLabel(raw, index, doc) {
  const heading = doc && (doc.querySelector("h1") && (doc.querySelector("h1").textContent || "").trim() || (doc.title || "").trim());
  const candidate = (heading || raw || "").trim();
  if (candidate && !looksLikePath(candidate)) return candidate;
  return "Chapter " + (index + 1);
}
function watchLongPress(doc, onRange, onTapHighlight) {
  suppressNativeSelection(doc);
  let timer = 0;
  let x = 0;
  let y = 0;
  let active = false;
  function clearTimer() {
    if (timer) {
      clearTimeout(timer);
      timer = 0;
    }
  }
  function cancel() {
    active = false;
    clearTimer();
  }
  function start(clientX, clientY) {
    cancel();
    x = clientX;
    y = clientY;
    active = true;
    timer = setTimeout(() => {
      active = false;
      timer = 0;
      const word = wordRangeAt(doc, x, y);
      if (word) onRange(word, x, y);
    }, 500);
  }
  function move(clientX, clientY) {
    if (!active) return;
    if (Math.abs(clientX - x) > 10 || Math.abs(clientY - y) > 10) cancel();
  }
  function end(clientX, clientY) {
    const awaiting = active && timer;
    const startX = x;
    const startY = y;
    cancel();
    if (!awaiting) return;
    if (Math.abs(clientX - startX) > 10 || Math.abs(clientY - startY) > 10) return;
    if (typeof onTapHighlight === "function") onTapHighlight(startX, startY);
  }
  doc.addEventListener("touchstart", (event) => {
    const touch = event.touches && event.touches[0];
    if (!touch) return;
    start(touch.clientX, touch.clientY);
  }, { passive: true });
  doc.addEventListener("touchmove", (event) => {
    const touch = event.touches && event.touches[0];
    if (!touch) return;
    move(touch.clientX, touch.clientY);
  }, { passive: true });
  doc.addEventListener("touchend", (event) => {
    const touch = event.changedTouches && event.changedTouches[0];
    end(touch ? touch.clientX : x, touch ? touch.clientY : y);
  });
  doc.addEventListener("touchcancel", cancel);
  doc.addEventListener("pointerdown", (event) => {
    if (event.pointerType === "touch") return;
    start(event.clientX, event.clientY);
  });
  doc.addEventListener("pointermove", (event) => {
    if (event.pointerType === "touch") return;
    move(event.clientX, event.clientY);
  });
  doc.addEventListener("pointerup", (event) => {
    if (event.pointerType === "touch") return;
    end(event.clientX, event.clientY);
  });
  doc.addEventListener("pointercancel", (event) => {
    if (event.pointerType === "touch") return;
    cancel();
  });
}
function rgba(hex) {
  const value = parseInt(hex.slice(1), 16);
  return "rgba(" + ((value >> 16) & 255) + "," + ((value >> 8) & 255) + "," + (value & 255) + "," + OPACITY + ")";
}
`;

export function pdfViewerHtml(): string {
  return `<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<style>
  html, body { margin: 0; background: #f6f5f3; -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; }
  #pages { padding: 12px 0 120px; }
  .page { position: relative; margin: 0 auto 16px; background: white; box-shadow: 0 1px 4px rgba(0,0,0,.12); }
  .page > canvas { display: block; width: 100%; height: 100%; }
  /* pdf.js 4.10 sizes spans as calc(var(--scale-factor) * Npx) and then scale(1/minFontSize). --scale-factor is the viewport scale, set on each page. */
  .textLayer { position: absolute; text-align: initial; inset: 0; overflow: hidden; line-height: 1; -webkit-text-size-adjust: none; text-size-adjust: none; transform-origin: 0 0; z-index: 2; -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; }
  .textLayer :is(span, br) { color: transparent; position: absolute; white-space: pre; transform-origin: 0% 0%; -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; }
  .marks { position: absolute; inset: 0; z-index: 1; pointer-events: none; }
  .mark { position: absolute; border-radius: 2px; }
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
${shared}
const pages = [];
const highlights = new Map();
let workerObjectUrl = null;
let lastEmittedPdfPage = null;
let pdfScrollRaf = 0;
let pdfListenersBound = false;
function pageRecord(element) {
  return pages.find((page) => page.element === element);
}
function paint(highlight, ignorePageHint) {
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
    for (const rect of range.getClientRects()) {
      const mark = document.createElement("div");
      mark.className = "mark";
      mark.dataset.id = highlight.id;
      mark.style.left = (rect.left - box.left) + "px";
      mark.style.top = (rect.top - box.top) + "px";
      mark.style.width = rect.width + "px";
      mark.style.height = rect.height + "px";
      mark.style.background = rgba(highlight.hex);
      marks.append(mark);
      painted += 1;
    }
  }
  return painted > 0;
}
function pdfHintResolves(highlight) {
  if (!highlight.page) return false;
  const page = pages.find((item) => item.pageNumber === highlight.page);
  if (!page) return false;
  return findQuote(page.text, highlight.quote, highlight.prefix, highlight.suffix) !== null;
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
  document.querySelectorAll('[data-id="' + escapeAttrValue(id) + '"]').forEach((node) => node.remove());
}
function locate(request) {
  for (const page of pages) {
    const span = findQuoteSpan(page.text, request.quote, request.prefix, request.suffix);
    if (!span) continue;
    const range = rangeFromIndexes(page.textLayer, span.start, span.end);
    const rects = [];
    if (range) {
      const box = page.element.getBoundingClientRect();
      for (const rect of range.getClientRects()) {
        const [x1, y1] = page.viewport.convertToPdfPoint(rect.left - box.left, rect.top - box.top);
        const [x2, y2] = page.viewport.convertToPdfPoint(rect.right - box.left, rect.bottom - box.top);
        rects.push([Math.min(x1, x2), Math.min(y1, y2), Math.max(x1, x2), Math.max(y1, y2)]);
      }
    }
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
function selectionFrom(range) {
  const pageElement = (range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement).closest(".page");
  const page = pages.find((item) => item.element === pageElement);
  if (!page) return;
  const start = pointIndex(page.textLayer, range.startContainer, range.startOffset);
  const end = pointIndex(page.textLayer, range.endContainer, range.endOffset);
  const quote = page.text.slice(Math.min(start, end), Math.max(start, end));
  if (!quote.trim()) return;
  const before = page.text.slice(0, Math.min(start, end));
  const after = page.text.slice(Math.max(start, end));
  const box = page.element.getBoundingClientRect();
  const rects = [];
  for (const rect of range.getClientRects()) {
    const [x1, y1] = page.viewport.convertToPdfPoint(rect.left - box.left, rect.top - box.top);
    const [x2, y2] = page.viewport.convertToPdfPoint(rect.right - box.left, rect.bottom - box.top);
    rects.push([Math.min(x1, x2), Math.min(y1, y2), Math.max(x1, x2), Math.max(y1, y2)]);
  }
  emit({
    type: "selection",
    quote,
    before,
    after,
    page: page.pageNumber,
    section: "Page " + page.pageNumber,
    rects,
  });
}

function currentPdfPage() {
  let best = 1;
  let bestVisible = 0;
  for (const page of pages) {
    const rect = page.element.getBoundingClientRect();
    const visible = Math.min(rect.bottom, window.innerHeight) - Math.max(rect.top, 0);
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
}
function onPdfScroll() {
  if (pdfScrollRaf) return;
  pdfScrollRaf = requestAnimationFrame(() => {
    pdfScrollRaf = 0;
    emitPdfLocation(false);
  });
}
function gotoPdf(page) {
  const target = pages.find((item) => item.pageNumber === page);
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
    const range = rangeFromIndexes(page.textLayer, index, index + quote.length);
    if (!range) break;
    page.element.scrollIntoView();
    emitPdfLocation(true);
    selectionFrom(range);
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
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index);
  const pdf = await pdfjs.getDocument({ data: bytes }).promise;
  const host = document.getElementById("pages");
  host.replaceChildren();
  pages.length = 0;
  const slices = [];
  const width = Math.max(document.documentElement.clientWidth - 24, 280);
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
    const pixelRatio = window.devicePixelRatio || 1;
    canvas.width = Math.floor(viewport.width * pixelRatio);
    canvas.height = Math.floor(viewport.height * pixelRatio);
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
    const renderContext = { canvasContext: canvas.getContext("2d"), viewport, canvas };
    if (pixelRatio !== 1) renderContext.transform = [pixelRatio, 0, 0, pixelRatio, 0, 0];
    await pdfPage.render(renderContext).promise;
    const content = await pdfPage.getTextContent();
    await new pdfjs.TextLayer({ textContentSource: content, container: textLayer, viewport }).render();
    const text = plainText(textLayer);
    pages.push({ pageNumber: number, element, textLayer, viewport, text });
    slices.push({ page: number, section: "Page " + number, text });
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
    watchLongPress(document, (range) => selectionFrom(range), (clientX, clientY) => {
      const id = highlightIdAtPoint(clientX, clientY);
      if (id) emit({ type: "open-highlight", id });
    });
    window.addEventListener("scroll", onPdfScroll, { passive: true });
  }
  if (startPage) gotoPdf(startPage);
  else emitPdfLocation(true);
}
window.__hostMessage = async (raw) => {
  const message = JSON.parse(raw);
  try {
    if (message.type === "open-pdf") await openPdf(message.base64, message.workerSource, message.page);
    else if (message.type === "restore") message.highlights.forEach(restoreHighlight);
    else if (message.type === "paint") paint(message.highlight);
    else if (message.type === "remove") removeHighlight(message.id);
    else if (message.type === "locate") emit(locate(Object.assign({ reason: "request" }, message)));
    else if (message.type === "select-quote") selectQuotePdf(message);
    else if (message.type === "goto" && message.page) gotoPdf(message.page);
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
  html, body, foliate-view { margin: 0; height: 100%; background: #f6f5f3; -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; }
  foliate-view { display: block; width: 100%; --overlayer-highlight-opacity: 0.38; }
</style>
</head>
<body>
<script type="module">
import "./foliate-js/view.js";
import { Overlayer } from "./foliate-js/overlayer.js";
${shared}
const view = document.createElement("foliate-view");
document.body.append(view);
const highlights = new Map();
let sections = [];
let epubRelocateBound = false;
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
async function paint(highlight) {
  const previous = highlights.get(highlight.id);
  if (previous && previous.cfi && previous.cfi !== highlight.cfi) {
    view.deleteAnnotation({ value: previous.cfi }).catch(() => {});
  }
  highlights.set(highlight.id, highlight);
  if (!highlight.cfi) return false;
  if (!(await epubCfiResolves(highlight.cfi))) return false;
  try {
    const result = await view.addAnnotation({ value: highlight.cfi, color: highlight.hex });
    return !!result;
  } catch (error) {
    return false;
  }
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
  event.detail.draw(Overlayer.highlight, { color: event.detail.annotation.color });
});
view.addEventListener("create-overlay", () => {
  for (const highlight of highlights.values()) paint(highlight);
});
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
view.addEventListener("load", (event) => {
  const { doc, index } = event.detail;
  const known = sections.find((item) => item.index === index);
  const text = known ? known.text : plainText(doc.body);
  watchLongPress(doc, (range) => {
    const start = pointIndex(doc.body, range.startContainer, range.startOffset);
    const end = pointIndex(doc.body, range.endContainer, range.endOffset);
    const quote = text.slice(Math.min(start, end), Math.max(start, end));
    if (!quote.trim()) return;
    emit({
      type: "selection",
      quote,
      before: text.slice(0, Math.min(start, end)),
      after: text.slice(Math.max(start, end)),
      cfi: view.getCFI(index, range),
      section: known ? known.section : epubSectionLabel("", index, doc),
      rects: [],
    });
  });
});
view.addEventListener("show-annotation", (event) => {
  const cfi = event.detail && event.detail.value;
  if (!cfi) return;
  for (const highlight of highlights.values()) {
    if (highlight.cfi === cfi) {
      emit({ type: "open-highlight", id: highlight.id });
      return;
    }
  }
});
function emitEpubLocation(detail) {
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
    if (cfi && typeof view.goTo === "function") {
      try {
        await view.goTo(cfi);
      } catch (error) {
        /* Keep emitting selection even if goTo rejects on a fixed/detached view. */
      }
    }
    emit({
      type: "selection",
      quote,
      before: item.text.slice(0, index),
      after: item.text.slice(index + quote.length),
      cfi,
      section: item.section,
      rects: [],
    });
    return;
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
  emit({
    type: "corpus",
    slices: sections.map((item) => ({ spineIndex: item.index, section: item.section, text: item.text })),
  });
}
window.__hostMessage = async (raw) => {
  const message = JSON.parse(raw);
  try {
    if (message.type === "open-epub") await openEpub(message.base64, message.cfi);
    else if (message.type === "restore") {
      for (const highlight of message.highlights) await restoreHighlight(highlight);
    }
    else if (message.type === "paint") await paint(message.highlight);
    else if (message.type === "remove") {
      const current = highlights.get(message.id);
      highlights.delete(message.id);
      if (current && current.cfi) view.deleteAnnotation({ value: current.cfi }).catch(() => {});
    }
    else if (message.type === "locate") emit(await locate(Object.assign({ reason: "request" }, message)));
    else if (message.type === "select-quote") await selectQuoteEpub(message);
    else if (message.type === "goto" && message.cfi) await gotoEpub(message.cfi);
  } catch (error) {
    emit({ type: "error", message: String(error && error.message || error) });
  }
};
emit({ type: "ready", format: "epub" });
</script>
</body>
</html>`;
}
