export const SHARED_VIEWER_SCRIPT = `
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
    const slice = text.slice(start, end);
    const wordRegex = /\\S+/g;
    const rawTokens = [];
    let wm;
    while ((wm = wordRegex.exec(slice)) !== null) {
      rawTokens.push({ start: start + wm.index, end: start + wm.index + wm[0].length, token: wm[0] });
    }
    if (!rawTokens.length) continue;
    const words = rawTokens.map((entry, idx) => {
      const punctMatch = entry.token.match(/([,.;:!?…—–-]+["')\\]”’]*)$/);
      const punct = punctMatch ? punctMatch[1] : "";
      const core = punct ? entry.token.slice(0, entry.token.length - punct.length) : entry.token;
      const nextStart = idx + 1 < rawTokens.length ? rawTokens[idx + 1].start : end;
      return {
        start: entry.start,
        end: entry.end,
        word: core || entry.token,
        trailing: punct + text.slice(entry.end, nextStart),
      };
    });
    sentences.push({ start, end, text: trimmed, words });
  }
  return sentences;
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
    topEl.style.cssText = "position:fixed;left:0;right:0;top:0;background:rgba(15,18,30,0.34);pointer-events:none;transition:height 0.12s ease,top 0.12s ease;";
    const botEl = doc.createElement("div");
    botEl.style.cssText = "position:fixed;left:0;right:0;background:rgba(15,18,30,0.34);pointer-events:none;transition:height 0.12s ease,top 0.12s ease;";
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
  .pacerLayer { position: absolute; inset: 0; z-index: 3; pointer-events: none; }
  .pacerSentence { position: absolute; border-radius: 3px; background: rgba(67, 83, 255, 0.10); pointer-events: none; }
  .pacerWord { position: absolute; border-radius: 3px; background: rgba(67, 83, 255, 0.28); pointer-events: none; }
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
const pages = [];
const highlights = new Map();
let workerObjectUrl = null;
let lastEmittedPdfPage = null;
let pdfScrollRaf = 0;
let pdfListenersBound = false;
const pdfPacer = {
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
};
function clearPdfPacerPaint() {
  for (const page of pages) {
    const layer = page.element.querySelector(".pacerLayer");
    if (layer) layer.replaceChildren();
  }
  updateSpotlightVeils(document, false, null);
}
function emitPdfPacerState() {
  const eff = pacerEffectiveWpm(pdfPacer.wpm, pdfPacer.elapsedSec, pdfPacer.rampEnabled, pdfPacer.rampTargetWpm);
  emit({
    type: "pacer-state",
    active: pdfPacer.active,
    playing: pdfPacer.playing,
    wpm: pdfPacer.wpm,
    effectiveWpm: eff,
    spotlight: pdfPacer.spotlight,
    rampEnabled: pdfPacer.rampEnabled,
    sentenceIndex: pdfPacer.sentenceIndex,
    sentenceCount: pdfPacer.sentences.length,
  });
}
function buildPdfPacerSentences() {
  const list = [];
  for (const page of pages) {
    const pageSentences = splitPacerSentences(page.text);
    for (const s of pageSentences) {
      list.push(Object.assign({ page }, s));
    }
  }
  return list;
}
function paintPdfPacer(scrollIntoView) {
  clearPdfPacerPaint();
  if (!pdfPacer.active || !pdfPacer.sentences.length) return;
  const item = pdfPacer.sentences[pdfPacer.sentenceIndex];
  if (!item) return;
  const page = item.page;
  const layer = page.element.querySelector(".pacerLayer");
  if (!layer) return;
  const box = page.element.getBoundingClientRect();
  const sentRange = rangeFromIndexes(page.textLayer, item.start, item.end);
  const sentClientRects = sentRange ? Array.from(sentRange.getClientRects()).filter((r) => r.width > 0 && r.height > 0) : [];
  for (const rect of sentClientRects) {
    const el = document.createElement("div");
    el.className = "pacerSentence";
    el.style.left = (rect.left - box.left) + "px";
    el.style.top = (rect.top - box.top) + "px";
    el.style.width = rect.width + "px";
    el.style.height = rect.height + "px";
    layer.append(el);
  }
  const word = item.words[pdfPacer.wordIndex];
  let anchorRect = sentClientRects[0] || null;
  if (word) {
    const wordRange = rangeFromIndexes(page.textLayer, word.start, word.end);
    const wordRects = wordRange ? Array.from(wordRange.getClientRects()).filter((r) => r.width > 0 && r.height > 0) : [];
    if (wordRects[0]) anchorRect = wordRects[0];
    for (const rect of wordRects) {
      const el = document.createElement("div");
      el.className = "pacerWord";
      el.style.left = (rect.left - box.left) + "px";
      el.style.top = (rect.top - box.top) + "px";
      el.style.width = rect.width + "px";
      el.style.height = rect.height + "px";
      layer.append(el);
    }
  }
  if (scrollIntoView && anchorRect) {
    const viewH = window.innerHeight || 600;
    const targetTop = viewH * 0.24;
    const targetBottom = viewH * 0.62;
    if (anchorRect.top < targetTop || anchorRect.bottom > targetBottom) {
      const delta = anchorRect.top - viewH * 0.34;
      window.scrollBy({ top: delta, behavior: "smooth" });
    }
  }
  updateSpotlightVeils(document, pdfPacer.spotlight, sentClientRects);
}
function schedulePdfPacerTick() {
  if (pdfPacer.timer) {
    clearTimeout(pdfPacer.timer);
    pdfPacer.timer = 0;
  }
  if (!pdfPacer.active || !pdfPacer.playing) return;
  const item = pdfPacer.sentences[pdfPacer.sentenceIndex];
  if (!item) {
    pdfPacer.playing = false;
    emitPdfPacerState();
    return;
  }
  const word = item.words[pdfPacer.wordIndex];
  const now = perfNow();
  if (pdfPacer.lastTickMs > 0) {
    pdfPacer.elapsedSec += Math.max(0, (now - pdfPacer.lastTickMs) / 1000);
  }
  pdfPacer.lastTickMs = now;
  const effWpm = pacerEffectiveWpm(pdfPacer.wpm, pdfPacer.elapsedSec, pdfPacer.rampEnabled, pdfPacer.rampTargetWpm);
  const delay = word
    ? pacerWordDwellMs(word.word, word.trailing, pdfPacer.wordIndex === item.words.length - 1, effWpm)
    : 220;
  pdfPacer.timer = setTimeout(() => {
    pdfPacer.timer = 0;
    if (!pdfPacer.active || !pdfPacer.playing) return;
    if (pdfPacer.wordIndex + 1 < item.words.length) {
      pdfPacer.wordIndex += 1;
      paintPdfPacer(false);
    } else if (pdfPacer.sentenceIndex + 1 < pdfPacer.sentences.length) {
      pdfPacer.sentenceIndex += 1;
      pdfPacer.wordIndex = 0;
      paintPdfPacer(true);
      emitPdfPacerState();
    } else {
      pdfPacer.playing = false;
      emitPdfPacerState();
      return;
    }
    schedulePdfPacerTick();
  }, delay);
}
function startPdfPacer(config) {
  stopPdfPacer(false);
  pdfPacer.wpm = clampPacerWpm(config.wpm);
  pdfPacer.spotlight = Boolean(config.spotlight);
  pdfPacer.rampEnabled = Boolean(config.rampEnabled);
  pdfPacer.rampTargetWpm = clampPacerWpm(config.rampTargetWpm);
  pdfPacer.elapsedSec = 0;
  pdfPacer.lastTickMs = perfNow();
  pdfPacer.sentences = buildPdfPacerSentences();
  if (!pdfPacer.sentences.length) {
    emitPdfPacerState();
    return;
  }
  const curPage = currentPdfPage();
  const startIdx = pdfPacer.sentences.findIndex((s) => s.page.pageNumber >= curPage);
  pdfPacer.sentenceIndex = startIdx >= 0 ? startIdx : 0;
  pdfPacer.wordIndex = 0;
  pdfPacer.active = true;
  pdfPacer.playing = true;
  paintPdfPacer(true);
  emitPdfPacerState();
  schedulePdfPacerTick();
}
function pausePdfPacer() {
  if (!pdfPacer.active) return;
  if (pdfPacer.timer) { clearTimeout(pdfPacer.timer); pdfPacer.timer = 0; }
  pdfPacer.playing = false;
  pdfPacer.lastTickMs = 0;
  emitPdfPacerState();
}
function resumePdfPacer() {
  if (!pdfPacer.active) return;
  if (pdfPacer.sentenceIndex >= pdfPacer.sentences.length) pdfPacer.sentenceIndex = 0;
  pdfPacer.playing = true;
  pdfPacer.lastTickMs = perfNow();
  paintPdfPacer(true);
  emitPdfPacerState();
  schedulePdfPacerTick();
}
function stopPdfPacer(shouldEmit) {
  if (pdfPacer.timer) { clearTimeout(pdfPacer.timer); pdfPacer.timer = 0; }
  pdfPacer.active = false;
  pdfPacer.playing = false;
  pdfPacer.sentences = [];
  pdfPacer.sentenceIndex = 0;
  pdfPacer.wordIndex = 0;
  pdfPacer.elapsedSec = 0;
  pdfPacer.lastTickMs = 0;
  clearPdfPacerPaint();
  if (shouldEmit !== false) emitPdfPacerState();
}
function stepPdfPacer(delta) {
  if (!pdfPacer.active || !pdfPacer.sentences.length) return;
  if (pdfPacer.timer) { clearTimeout(pdfPacer.timer); pdfPacer.timer = 0; }
  pdfPacer.sentenceIndex = Math.min(pdfPacer.sentences.length - 1, Math.max(0, pdfPacer.sentenceIndex + delta));
  pdfPacer.wordIndex = 0;
  paintPdfPacer(true);
  emitPdfPacerState();
  if (pdfPacer.playing) schedulePdfPacerTick();
}
function configurePdfPacer(config) {
  const prevWpm = pdfPacer.wpm;
  pdfPacer.wpm = clampPacerWpm(config.wpm);
  pdfPacer.spotlight = Boolean(config.spotlight);
  pdfPacer.rampEnabled = Boolean(config.rampEnabled);
  pdfPacer.rampTargetWpm = clampPacerWpm(config.rampTargetWpm);
  if (pdfPacer.wpm !== prevWpm || !pdfPacer.rampEnabled) {
    pdfPacer.elapsedSec = 0;
    pdfPacer.lastTickMs = pdfPacer.playing ? perfNow() : 0;
  }
  if (pdfPacer.active) {
    paintPdfPacer(false);
    emitPdfPacerState();
    if (pdfPacer.playing) schedulePdfPacerTick();
  }
}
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
    if (pdfPacer.active && pdfPacer.spotlight) paintPdfPacer(false);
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
    const pacerLayer = document.createElement("div");
    pacerLayer.className = "pacerLayer";
    element.append(pacerLayer);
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
    if (message.type === "open-pdf") { stopPdfPacer(false); await openPdf(message.base64, message.workerSource, message.page); }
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
    else if (message.type === "pacer-start") startPdfPacer(message);
    else if (message.type === "pacer-pause") pausePdfPacer();
    else if (message.type === "pacer-resume") resumePdfPacer();
    else if (message.type === "pacer-stop") stopPdfPacer(true);
    else if (message.type === "pacer-step") stepPdfPacer(message.delta);
    else if (message.type === "pacer-config") configurePdfPacer(message);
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
${SHARED_VIEWER_SCRIPT}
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
let liveEpubDoc = null;
let liveEpubIndex = 0;
const epubPacer = {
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
function clearEpubPacerPaint(doc) {
  const target = doc || epubPacer.doc || liveEpubDoc;
  if (!target) return;
  const layer = target.getElementById("reader-epub-pacer-layer");
  if (layer) layer.remove();
  updateSpotlightVeils(target, false, null);
}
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
function paintEpubPacer(ensureVisible) {
  const doc = epubPacer.doc || liveEpubDoc;
  if (!doc || !doc.body) return;
  clearEpubPacerPaint(doc);
  if (!epubPacer.active || !epubPacer.sentences.length) return;
  const item = epubPacer.sentences[epubPacer.sentenceIndex];
  if (!item) return;
  const sentRange = rangeFromIndexes(doc.body, item.start, item.end);
  if (ensureVisible && sentRange && typeof view.goTo === "function") {
    try {
      const firstRect = sentRange.getClientRects()[0];
      const win = doc.defaultView || window;
      if (firstRect && (firstRect.left < 0 || firstRect.right > win.innerWidth || firstRect.top < 0 || firstRect.bottom > win.innerHeight)) {
        const cfi = view.getCFI(epubPacer.sectionIndex, sentRange);
        if (cfi) view.goTo(cfi).catch(() => {});
      }
    } catch (e) { /* keep painting even if goTo is unavailable */ }
  }
  const layer = doc.createElement("div");
  layer.id = "reader-epub-pacer-layer";
  layer.style.cssText = "position:fixed;inset:0;pointer-events:none;z-index:2147482999;";
  const sentRects = sentRange ? Array.from(sentRange.getClientRects()).filter((r) => r.width > 0 && r.height > 0) : [];
  for (const r of sentRects) {
    const box = doc.createElement("div");
    box.style.cssText = "position:fixed;border-radius:3px;pointer-events:none;background:rgba(67,83,255,0.10);left:" + r.left + "px;top:" + r.top + "px;width:" + r.width + "px;height:" + r.height + "px;";
    layer.append(box);
  }
  const word = item.words[epubPacer.wordIndex];
  if (word) {
    const wordRange = rangeFromIndexes(doc.body, word.start, word.end);
    const wordRects = wordRange ? Array.from(wordRange.getClientRects()).filter((r) => r.width > 0 && r.height > 0) : [];
    for (const r of wordRects) {
      const box = doc.createElement("div");
      box.style.cssText = "position:fixed;border-radius:3px;pointer-events:none;background:rgba(67,83,255,0.28);left:" + r.left + "px;top:" + r.top + "px;width:" + r.width + "px;height:" + r.height + "px;";
      layer.append(box);
    }
  }
  doc.body.append(layer);
  updateSpotlightVeils(doc, epubPacer.spotlight, sentRects);
}
function loadEpubPacerDoc(doc, index) {
  if (!doc || !doc.body) return false;
  clearEpubPacerPaint(epubPacer.doc);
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
      paintEpubPacer(false);
    } else if (epubPacer.sentenceIndex + 1 < epubPacer.sentences.length) {
      epubPacer.sentenceIndex += 1;
      epubPacer.wordIndex = 0;
      paintEpubPacer(true);
      emitEpubPacerState();
    } else if (typeof view.next === "function") {
      epubPacer.playing = false;
      emitEpubPacerState();
      view.next().catch(() => {});
      return;
    } else {
      epubPacer.playing = false;
      emitEpubPacerState();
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
  paintEpubPacer(true);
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
  if (!epubPacer.sentences.length && !loadEpubPacerDoc(liveEpubDoc, liveEpubIndex)) return;
  epubPacer.playing = true;
  epubPacer.lastTickMs = perfNow();
  paintEpubPacer(true);
  emitEpubPacerState();
  scheduleEpubPacerTick();
}
function stopEpubPacer(shouldEmit) {
  if (epubPacer.timer) { clearTimeout(epubPacer.timer); epubPacer.timer = 0; }
  epubPacer.active = false;
  epubPacer.playing = false;
  epubPacer.sentences = [];
  epubPacer.sentenceIndex = 0;
  epubPacer.wordIndex = 0;
  epubPacer.elapsedSec = 0;
  epubPacer.lastTickMs = 0;
  clearEpubPacerPaint();
  epubPacer.doc = null;
  if (shouldEmit !== false) emitEpubPacerState();
}
function stepEpubPacer(delta) {
  if (!epubPacer.active || !epubPacer.sentences.length) return;
  if (epubPacer.timer) { clearTimeout(epubPacer.timer); epubPacer.timer = 0; }
  epubPacer.sentenceIndex = Math.min(epubPacer.sentences.length - 1, Math.max(0, epubPacer.sentenceIndex + delta));
  epubPacer.wordIndex = 0;
  paintEpubPacer(true);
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
    paintEpubPacer(false);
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
  liveEpubDoc = doc;
  liveEpubIndex = index;
  if (epubPacer.active) {
    loadEpubPacerDoc(doc, index);
    paintEpubPacer(false);
    emitEpubPacerState();
  }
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
    if (message.type === "open-epub") { stopEpubPacer(false); await openEpub(message.base64, message.cfi); }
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

export { markdownViewerHtml } from "./markdownViewerHtml";
