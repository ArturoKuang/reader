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
const READING_THEMES = {
  original: { bg: "#FFFFFF", ink: "#1C1C1E", secondary: "#525258", line: "#E5E3DF", codeBg: "#F4F3EF", link: "#1D63D8", canvas: "#F6F5F3" },
  paper: { bg: "#F8F2E4", ink: "#2B2118", secondary: "#6B5B4B", line: "#E2D7C3", codeBg: "#EFE6D5", link: "#8B4513", canvas: "#EFE7D6" },
  quiet: { bg: "#1F2329", ink: "#D5DAE0", secondary: "#8E97A4", line: "#323842", codeBg: "#282D35", link: "#60A5FA", canvas: "#181B20" },
  night: { bg: "#121214", ink: "#E6E6EA", secondary: "#9898A2", line: "#2C2C32", codeBg: "#1E1E24", link: "#60A5FA", canvas: "#0C0C0E" },
};
const FONT_STACKS = {
  original: "",
  serif: "Georgia, 'New York', 'Iowan Old Style', 'Times New Roman', serif",
  sans: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Roboto, sans-serif",
  charter: "Charter, 'Bitstream Charter', Georgia, serif",
  mono: "ui-monospace, 'SF Mono', Menlo, Consolas, monospace",
};
const LINE_HEIGHTS = { tight: 1.38, comfortable: 1.62, loose: 1.88 };
const MARGINS_PX = { narrow: 14, normal: 22, wide: 34 };
let activeTtsChunk = -1;
function stopTtsSpeech() {
  activeTtsChunk = -1;
  try {
    if (typeof window !== "undefined" && window.speechSynthesis) {
      window.speechSynthesis.cancel();
    }
  } catch (e) {}
}
function speakTtsChunk(message) {
  stopTtsSpeech();
  const idx = message.chunkIndex;
  activeTtsChunk = idx;
  if (typeof window === "undefined" || !window.speechSynthesis || typeof SpeechSynthesisUtterance !== "function") {
    emit({ type: "tts-event", state: "error", chunkIndex: idx, message: "Read Aloud speech synthesis is unavailable on this device." });
    return;
  }
  try {
    const utter = new SpeechSynthesisUtterance(String(message.text || ""));
    utter.rate = typeof message.rate === "number" ? message.rate : 1.0;
    utter.onstart = () => {
      if (activeTtsChunk === idx) emit({ type: "tts-event", state: "started", chunkIndex: idx });
    };
    utter.onend = () => {
      if (activeTtsChunk === idx) emit({ type: "tts-event", state: "ended", chunkIndex: idx });
    };
    utter.onerror = (ev) => {
      if (activeTtsChunk === idx) {
        emit({ type: "tts-event", state: "error", chunkIndex: idx, message: (ev && ev.error) || "Speech error" });
      }
    };
    window.speechSynthesis.speak(utter);
  } catch (err) {
    emit({ type: "tts-event", state: "error", chunkIndex: idx, message: String(err && err.message || err) });
  }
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
      if (id) {
        emit({ type: "open-highlight", id });
      } else {
        emit({ type: "tap-center" });
      }
    });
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
    const box = page.element.getBoundingClientRect();
    while (pos < hay.length) {
      const idx = hay.indexOf(lower, pos);
      if (idx < 0) break;
      const range = rangeFromIndexes(page.textLayer, idx, idx + needle.length);
      if (range && host) {
        const rects = Array.from(range.getClientRects()).filter((r) => r.width > 0 && r.height > 0);
        const els = rects.map((r) => {
          const el = document.createElement("div");
          el.className = "find-mark";
          el.style.left = (r.left - box.left) + "px";
          el.style.top = (r.top - box.top) + "px";
          el.style.width = r.width + "px";
          el.style.height = r.height + "px";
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
  pdfCurrentPage = Math.max(1, Math.min(pages.length || 1, pageNum || 1));
  if (!document.body.classList.contains("pdf-single")) return;
  pages.forEach((p) => p.element.classList.toggle("pdf-active-page", p.pageNumber === pdfCurrentPage));
}
function applyPdfAppearance(app) {
  pdfAppearance = app;
  const theme = READING_THEMES[app.theme] || READING_THEMES.original;
  document.documentElement.style.background = theme.canvas;
  document.body.style.background = theme.canvas;
  const isSingle = app.pdfLayout === "single";
  document.body.classList.toggle("pdf-single", isSingle);
  const zoom = typeof app.pdfZoom === "number" ? Math.max(0.75, Math.min(2.5, app.pdfZoom)) : 1.0;
  const host = document.getElementById("pages");
  if (host) {
    host.style.transformOrigin = "top center";
    host.style.transform = zoom === 1 ? "" : "scale(" + zoom + ")";
  }
  if (isSingle) showPdfSinglePage(lastEmittedPdfPage || pdfCurrentPage || 1);
}
function applyPdfRotations(rotations) {
  for (const page of pages) {
    const deg = rotations && typeof rotations[String(page.pageNumber)] === "number" ? rotations[String(page.pageNumber)] : 0;
    page.element.style.transform = deg ? "rotate(" + deg + "deg)" : "";
    page.element.style.marginTop = deg === 90 || deg === 270 ? "32px" : "";
    page.element.style.marginBottom = deg === 90 || deg === 270 ? "48px" : "16px";
  }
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
    else if (message.type === "goto" && message.page) {
      showPdfSinglePage(message.page);
      gotoPdf(message.page);
    }
    else if (message.type === "set-appearance") applyPdfAppearance(message.appearance);
    else if (message.type === "set-rotations") applyPdfRotations(message.rotations || {});
    else if (message.type === "find") runPdfFind(message.query);
    else if (message.type === "find-step") focusPdfFind(pdfFindIndex + (message.direction === "prev" ? -1 : 1));
    else if (message.type === "find-clear") clearPdfFind();
    else if (message.type === "tts-speak") {
      if (message.followAlong && message.page) {
        showPdfSinglePage(message.page);
        gotoPdf(message.page);
      }
      speakTtsChunk(message);
    }
    else if (message.type === "tts-stop") stopTtsSpeech();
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
let epubAppearance = null;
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
  const font = FONT_STACKS[epubAppearance.font] || "";
  const scale = typeof epubAppearance.fontScale === "number" ? epubAppearance.fontScale : 1.0;
  const lh = LINE_HEIGHTS[epubAppearance.lineSpacing] || 1.62;
  const margin = MARGINS_PX[epubAppearance.margins] || 22;
  const align = epubAppearance.justify ? "justify" : "left";
  style.textContent =
    "html, body { background: " + theme.bg + " !important; color: " + theme.ink + " !important; " +
    (font ? "font-family: " + font + " !important; " : "") +
    "font-size: " + Math.round(scale * 100) + "% !important; " +
    "line-height: " + lh + " !important; " +
    "padding-left: " + margin + "px !important; padding-right: " + margin + "px !important; " +
    "text-align: " + align + " !important; } " +
    "a { color: " + theme.link + " !important; } " +
    "pre, code { background: " + theme.codeBg + " !important; }";
}

function applyEpubAppearance(app) {
  epubAppearance = app;
  const theme = READING_THEMES[app.theme] || READING_THEMES.original;
  document.documentElement.style.background = theme.bg;
  document.body.style.background = theme.bg;
  for (const doc of epubLoadedDocs) applyEpubCssToDoc(doc);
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
  epubLoadedDocs.add(doc);
  applyEpubCssToDoc(doc);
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
  }, () => {
    emit({ type: "tap-center" });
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
    else if (message.type === "goto" && message.href) await gotoEpub(message.href);
    else if (message.type === "set-appearance") applyEpubAppearance(message.appearance);
    else if (message.type === "find") await runEpubFind(message.query);
    else if (message.type === "find-step") await stepEpubFind(epubFindIndex + (message.direction === "prev" ? -1 : 1));
    else if (message.type === "find-clear") {
      epubFindResults = [];
      epubFindIndex = -1;
      emit({ type: "find-result", query: "", total: 0, active: 0 });
    }
    else if (message.type === "tts-speak") speakTtsChunk(message);
    else if (message.type === "tts-stop") stopTtsSpeech();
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
  return `<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
<style>
  :root {
    --md-bg: #FFFFFF;
    --md-ink: #1C1C1E;
    --md-secondary: #525258;
    --md-line: #E5E3DF;
    --md-code-bg: #F4F3EF;
    --md-link: #1D63D8;
    --md-font: Georgia, 'New York', 'Iowan Old Style', serif;
    --md-scale: 1;
    --md-lh: 1.62;
    --md-margin: 22px;
    --md-align: left;
  }
  html, body {
    margin: 0;
    padding: 0;
    background: var(--md-bg);
    color: var(--md-ink);
    font-family: var(--md-font);
    font-size: calc(17px * var(--md-scale));
    line-height: var(--md-lh);
    -webkit-user-select: none;
    user-select: none;
    -webkit-touch-callout: none;
  }
  article#doc {
    max-width: 720px;
    margin: 0 auto;
    padding: 20px var(--md-margin) 120px;
    text-align: var(--md-align);
    overflow-wrap: anywhere;
  }
  h1, h2, h3, h4, h5, h6 {
    font-family: -apple-system, BlinkMacSystemFont, 'SF Pro Display', sans-serif;
    line-height: 1.25;
    margin-top: 1.6em;
    margin-bottom: 0.55em;
    text-wrap: balance;
  }
  h1 { font-size: 1.65em; border-bottom: 1px solid var(--md-line); padding-bottom: 0.35em; }
  h2 { font-size: 1.35em; }
  h3 { font-size: 1.15em; }
  p { margin: 0 0 1em; }
  a { color: var(--md-link); text-decoration: underline; }
  blockquote {
    margin: 1em 0;
    padding: 0.1em 0 0.1em 14px;
    border-left: 2.5px solid var(--md-line);
    color: var(--md-secondary);
    font-style: italic;
  }
  code {
    font-family: ui-monospace, 'SF Mono', Menlo, monospace;
    font-size: 0.88em;
    background: var(--md-code-bg);
    padding: 0.12em 0.35em;
    border-radius: 4px;
  }
  .md-code-block {
    margin: 1em 0;
    border: 1px solid var(--md-line);
    border-radius: 8px;
    overflow: hidden;
    background: var(--md-code-bg);
  }
  .md-code-lang {
    font-family: -apple-system, sans-serif;
    font-size: 11px;
    text-transform: uppercase;
    letter-spacing: 0.05em;
    color: var(--md-secondary);
    padding: 6px 12px;
    border-bottom: 1px solid var(--md-line);
  }
  .md-code-block pre { margin: 0; padding: 12px; overflow-x: auto; font-size: 0.85em; line-height: 1.45; }
  .md-code-block code { background: transparent; padding: 0; }
  .md-mermaid {
    margin: 1.2em 0;
    border: 1px solid var(--md-line);
    border-radius: 8px;
    background: var(--md-code-bg);
    overflow: hidden;
  }
  .md-mermaid-head {
    display: flex;
    align-items: center;
    justify-content: space-between;
    padding: 6px 12px;
    border-bottom: 1px solid var(--md-line);
    font-family: -apple-system, sans-serif;
    font-size: 12px;
    color: var(--md-secondary);
  }
  .md-mermaid-toggle {
    background: transparent;
    border: 1px solid var(--md-line);
    color: var(--md-ink);
    border-radius: 6px;
    padding: 4px 10px;
    min-height: 32px;
    font-size: 12px;
    cursor: pointer;
  }
  .md-mermaid-preview, .md-mermaid-source {
    margin: 0;
    padding: 12px;
    overflow-x: auto;
    font-family: ui-monospace, 'SF Mono', Menlo, monospace;
    font-size: 13px;
    line-height: 1.45;
  }
  .md-math-inline { font-family: Georgia, serif; font-style: italic; background: var(--md-code-bg); padding: 0.08em 0.3em; border-radius: 4px; }
  .md-math-block { margin: 1em 0; padding: 12px 16px; background: var(--md-code-bg); border-radius: 8px; text-align: center; font-family: Georgia, serif; font-style: italic; overflow-x: auto; }
  .md-wikilink { color: var(--md-link); border-bottom: 1px dashed var(--md-link); }
  .md-table-wrap { overflow-x: auto; margin: 1em 0; }
  table { border-collapse: collapse; width: 100%; font-size: 0.92em; }
  th, td { border: 1px solid var(--md-line); padding: 8px 10px; text-align: left; }
  th { background: var(--md-code-bg); font-weight: 600; }
  ul, ol { padding-left: 1.4em; margin: 0 0 1em; }
  li.md-task { list-style: none; margin-left: -1.2em; }
  hr { border: none; border-top: 1px solid var(--md-line); margin: 1.6em 0; }
  mark.reader-hl { color: inherit; border-radius: 2px; padding: 0 1px; cursor: pointer; }
  mark.reader-find { background: rgba(242, 201, 76, 0.55); color: inherit; border-radius: 2px; }
  mark.reader-find.active { background: rgba(29, 99, 216, 0.38); outline: 2px solid #1D63D8; }
</style>
</head>
<body>
<article id="doc"></article>
<script>
${shared}
const docEl = document.getElementById("doc");
let docText = "";
let tocList = [];
const hlMap = new Map();
let findMarks = [];
let findIndex = -1;
let mdBound = false;
let scrollTimer = null;

function activeSectionTitle() {
  const headings = docEl.querySelectorAll("h1, h2, h3, h4, h5, h6");
  let current = "";
  for (const h of headings) {
    if (h.getBoundingClientRect().top <= 96) current = h.textContent || "";
    else break;
  }
  return current || (tocList[0] ? tocList[0].label : "Markdown");
}

function emitMdLocation() {
  const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
  const fraction = Math.max(0, Math.min(1, window.scrollY / maxScroll));
  emit({
    type: "location",
    format: "markdown",
    section: activeSectionTitle(),
    scrollFraction: fraction,
  });
}

function unwrapMarks(selector) {
  docEl.querySelectorAll(selector).forEach((mark) => {
    const parent = mark.parentNode;
    if (!parent) return;
    while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
    parent.removeChild(mark);
    parent.normalize();
  });
}

function paintHighlight(highlight) {
  hlMap.set(highlight.id, highlight);
  unwrapMarks('mark.reader-hl[data-hl-id="' + escapeAttrValue(highlight.id) + '"]');
  const text = plainText(docEl);
  const span = findQuoteSpan(text, highlight.quote, highlight.prefix, highlight.suffix);
  if (!span) return;
  const range = rangeFromIndexes(docEl, span.start, span.end);
  if (!range) return;
  try {
    const mark = document.createElement("mark");
    mark.className = "reader-hl";
    mark.dataset.hlId = highlight.id;
    mark.style.background = rgba(highlight.hex);
    range.surroundContents(mark);
  } catch (e) {}
}

function applyMdAppearance(app) {
  const theme = READING_THEMES[app.theme] || READING_THEMES.original;
  const root = document.documentElement.style;
  root.setProperty("--md-bg", theme.bg);
  root.setProperty("--md-ink", theme.ink);
  root.setProperty("--md-secondary", theme.secondary);
  root.setProperty("--md-line", theme.line);
  root.setProperty("--md-code-bg", theme.codeBg);
  root.setProperty("--md-link", theme.link);
  root.setProperty("--md-font", FONT_STACKS[app.font] || "Georgia, 'New York', serif");
  root.setProperty("--md-scale", String(app.fontScale || 1));
  root.setProperty("--md-lh", String(LINE_HEIGHTS[app.lineSpacing] || 1.62));
  root.setProperty("--md-margin", (MARGINS_PX[app.margins] || 22) + "px");
  root.setProperty("--md-align", app.justify ? "justify" : "left");
}

function clearMdFind() {
  unwrapMarks("mark.reader-find");
  findMarks = [];
  findIndex = -1;
}

function focusMdFind(nextIdx, query) {
  if (!findMarks.length) return;
  findIndex = ((nextIdx % findMarks.length) + findMarks.length) % findMarks.length;
  findMarks.forEach((m, i) => m.classList.toggle("active", i === findIndex));
  findMarks[findIndex].scrollIntoView({ behavior: "smooth", block: "center" });
  emit({ type: "find-result", query: query || "", total: findMarks.length, active: findIndex + 1 });
}

let lastFindQuery = "";
function runMdFind(query) {
  clearMdFind();
  lastFindQuery = String(query || "").trim();
  if (!lastFindQuery) {
    emit({ type: "find-result", query: "", total: 0, active: 0 });
    return;
  }
  const lower = lastFindQuery.toLowerCase();
  const walker = document.createTreeWalker(docEl, NodeFilter.SHOW_TEXT);
  const nodes = [];
  let n;
  while ((n = walker.nextNode())) {
    if (n.parentElement && n.parentElement.closest('[data-md-skip="true"]')) continue;
    nodes.push(n);
  }
  for (const textNode of nodes) {
    let val = textNode.nodeValue || "";
    let idx = val.toLowerCase().indexOf(lower);
    let current = textNode;
    while (idx >= 0) {
      const after = current.splitText(idx);
      const tail = after.splitText(lastFindQuery.length);
      const mark = document.createElement("mark");
      mark.className = "reader-find";
      mark.textContent = after.nodeValue;
      after.parentNode.replaceChild(mark, after);
      findMarks.push(mark);
      current = tail;
      val = current.nodeValue || "";
      idx = val.toLowerCase().indexOf(lower);
    }
  }
  if (findMarks.length > 0) focusMdFind(0, lastFindQuery);
  else emit({ type: "find-result", query: lastFindQuery, total: 0, active: 0 });
}

function openMarkdown(message) {
  const started = perfNow();
  docEl.innerHTML = message.html || "";
  docText = plainText(docEl);
  tocList = Array.isArray(message.toc) ? message.toc : [];
  docEl.querySelectorAll("[data-toggle-source]").forEach((btn) => {
    btn.addEventListener("click", (ev) => {
      ev.stopPropagation();
      const fig = btn.closest(".md-mermaid");
      if (!fig) return;
      const src = fig.querySelector(".md-mermaid-source");
      const prev = fig.querySelector(".md-mermaid-preview");
      if (!src || !prev) return;
      const showingSource = !src.hidden;
      src.hidden = showingSource;
      prev.hidden = !showingSource;
      btn.textContent = showingSource ? "Source" : "Diagram";
    });
  });
  if (!mdBound) {
    mdBound = true;
    watchLongPress(document, (range) => {
      const text = plainText(docEl);
      const start = pointIndex(docEl, range.startContainer, range.startOffset);
      const end = pointIndex(docEl, range.endContainer, range.endOffset);
      const quote = text.slice(Math.min(start, end), Math.max(start, end));
      if (!quote.trim()) return;
      emit({
        type: "selection",
        quote,
        before: text.slice(0, Math.min(start, end)),
        after: text.slice(Math.max(start, end)),
        section: activeSectionTitle(),
        rects: [],
      });
    }, (clientX, clientY) => {
      const target = document.elementFromPoint(clientX, clientY);
      const hl = target && target.closest ? target.closest("mark.reader-hl") : null;
      if (hl && hl.dataset.hlId) {
        emit({ type: "open-highlight", id: hl.dataset.hlId });
      } else if (!target || !target.closest || !target.closest("a, button")) {
        emit({ type: "tap-center" });
      }
    });
    window.addEventListener("scroll", () => {
      if (scrollTimer) clearTimeout(scrollTimer);
      scrollTimer = setTimeout(emitMdLocation, 140);
    }, { passive: true });
  }
  if (tocList.length > 0) emit({ type: "toc", items: tocList });
  emit({ type: "perf", mark: "open-to-first-render", format: "markdown", durationMs: Math.max(0, perfNow() - started) });
  emit({ type: "corpus", slices: [{ section: activeSectionTitle(), text: docText }] });
  if (typeof message.scrollFraction === "number" && message.scrollFraction > 0) {
    const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
    window.scrollTo(0, Math.round(message.scrollFraction * maxScroll));
  }
  emitMdLocation();
}

window.__hostMessage = async (raw) => {
  const message = JSON.parse(raw);
  try {
    if (message.type === "open-markdown") openMarkdown(message);
    else if (message.type === "restore") (message.highlights || []).forEach(paintHighlight);
    else if (message.type === "paint") paintHighlight(message.highlight);
    else if (message.type === "remove") {
      hlMap.delete(message.id);
      unwrapMarks('mark.reader-hl[data-hl-id="' + escapeAttrValue(message.id) + '"]');
    }
    else if (message.type === "goto" && message.anchorId) {
      const target = document.getElementById(message.anchorId);
      if (target) target.scrollIntoView({ behavior: "smooth", block: "start" });
      emitMdLocation();
    }
    else if (message.type === "goto" && typeof message.scrollFraction === "number") {
      const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
      window.scrollTo({ top: Math.round(message.scrollFraction * maxScroll), behavior: "smooth" });
      emitMdLocation();
    }
    else if (message.type === "set-appearance") applyMdAppearance(message.appearance);
    else if (message.type === "find") runMdFind(message.query);
    else if (message.type === "find-step") focusMdFind(findIndex + (message.direction === "prev" ? -1 : 1), lastFindQuery);
    else if (message.type === "find-clear") {
      clearMdFind();
      emit({ type: "find-result", query: "", total: 0, active: 0 });
    }
    else if (message.type === "tts-speak") speakTtsChunk(message);
    else if (message.type === "tts-stop") stopTtsSpeech();
  } catch (error) {
    emit({ type: "error", message: String(error && error.message || error) });
  }
};
emit({ type: "ready", format: "markdown" });
</script>
</body>
</html>`;
}
