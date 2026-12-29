import { CONTINUOUS_PACER_SCRIPT } from "./playbackScript";
import { HTML_ARTICLE_SCRIPT } from "./htmlArticle";
import { MARKDOWN_STYLESHEET } from "../markdown/styles";

export function buildMarkdownViewer(SHARED_VIEWER_SCRIPT: string): string {
  return `<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8" />
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline' file:; img-src data:; font-src data: file:;" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<style>
${MARKDOWN_STYLESHEET}
/* Leaves room for help beside the text. */
@media (min-width: 1000px) { #article-wrap { max-width: min(720px, 100vw - 380px); } }
</style>
</head>
<body>
<div id="article-wrap">
  <div id="marks"></div>
  <article id="reader-md-article"></article>
</div>
<script>
${SHARED_VIEWER_SCRIPT}
const MERMAID_URL = "./mermaid/mermaid.min.js";
const MERMAID_SHADOW_CSS = ":host { display: block; } svg { display: block; margin: 0 auto; height: auto; }";
const MERMAID_SECURE = ["secure", "securityLevel", "startOnLoad", "maxTextSize", "maxEdges", "suppressErrorRendering", "theme", "themeVariables", "themeCSS", "darkMode", "fontFamily", "htmlLabels"];
const MERMAID_MIN_FIT = 0.75;

const sections = [];
const highlights = new Map();
let docTitle = "Markdown";
let listenersBound = false;
let scrollRaf = 0;
let lastEmittedKey = "";
let sectionJump = null;
let mermaidLoader = null;
let mermaidRunning = null;
let mermaidAgain = false;
let mermaidCounter = 0;
let findMarks = [];
let findIndex = -1;
let lastFindQuery = "";

${CONTINUOUS_PACER_SCRIPT}
// Measure once when playback starts. A long note may have no headings.
function markdownPlaybackStart() {
  const section = currentMarkdownSection();
  const box = section.element?.getBoundingClientRect();
  if (box && box.top < room.top) {
    const caret = document.caretRangeFromPoint?.(box.left + 1, room.top + 8);
    const node = caret?.startContainer;
    if (node?.nodeType === 3 && section.element.contains(node) && !isExcludedNode(node)) {
      return { markdownSection: section.index, offset: mdPointIndex(section.element, node, caret.startOffset) };
    }
  }
  return { markdownSection: section.index, offset: 0 };
}
function buildPacerPlan() {
  const sentences = [];
  for (const section of sections) {
    for (const sentence of splitPacerSentences(section.text)) {
      sentence.section = section;
      sentences.push(sentence);
    }
  }
  const { markdownSection, offset } = markdownPlaybackStart();
  const first = sentences.findIndex((s) => s.section.index > markdownSection ||
    (s.section.index === markdownSection && s.end > offset));
  return { sentences, first: first < 0 ? sentences.length - 1 : first };
}
function paintPacer(reveal = revealPassage) {
  const item = pacer.sentences[pacer.sentenceIndex];
  if (!pacer.active || !item) return;
  paintPassage(item.section.element, item, item.words[pacer.wordIndex], pacer.spotlight,
    document.getElementById("article-wrap"), reveal, isExcludedNode);
}
function followMarkdown(message, reveal = revealPassage) {
  const section = sections.find((s) => s.index === message.markdownSection);
  if (section) paintPassage(section.element, message, null, false,
    document.getElementById("article-wrap"), reveal, isExcludedNode);
}
function refreshPlayback() {
  if (!passage) return;
  const item = passage.item;
  clearPassage();
  if (pacer.active) paintPacer(null);
  else followMarkdown(item, null);
}
function isExcludedNode(node) {
  const element = node && (node.nodeType === 1 ? node : node.parentElement);
  return !!(element && element.closest('[data-md-exclude="true"], figure.md-mermaid, details.md-frontmatter'));
}
function mdPlainText(root) {
  let text = "";
  const walker = root.ownerDocument.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let node;
  while ((node = walker.nextNode())) {
    if (isExcludedNode(node)) continue;
    text += node.nodeValue || "";
  }
  return text;
}
function mdPointIndex(root, target, offset) {
  let count = 0;
  const walker = root.ownerDocument.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let node;
  while ((node = walker.nextNode())) {
    if (isExcludedNode(node)) continue;
    if (node === target) return count + offset;
    count += (node.nodeValue || "").length;
  }
  return count;
}
function mdRangeFromIndexes(root, start, end) {
  const doc = root.ownerDocument;
  const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let seen = 0;
  let startNode = null;
  let startOffset = 0;
  let endNode = null;
  let endOffset = 0;
  let node;
  while ((node = walker.nextNode())) {
    if (isExcludedNode(node)) continue;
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
function parseMdLoc(raw) {
  if (typeof raw !== "string" || !raw.startsWith("mdloc(")) return null;
  const close = raw.indexOf(")");
  if (close < 0) return null;
  const fields = {};
  for (const part of raw.slice(6, close).split(",")) {
    const eq = part.indexOf("=");
    if (eq > 0) fields[part.slice(0, eq)] = part.slice(eq + 1);
  }
  const sectionIndex = fields.s !== undefined ? Number(fields.s) : NaN;
  if (!Number.isInteger(sectionIndex) || sectionIndex < 0 || typeof fields.a !== "string") return null;
  return { sectionIndex, anchorID: fields.a };
}
function makeMdLoc(sectionIndex, anchorID, start, end) {
  let value = "mdloc(s=" + sectionIndex + ",a=" + anchorID;
  if (typeof start === "number") value += ",o=" + start;
  if (typeof end === "number") value += ",e=" + end;
  return value + ")";
}
function sectionForHint(cfi) {
  const parsed = parseMdLoc(cfi);
  if (!parsed) return null;
  return (
    sections.find((item) => item.anchorID === parsed.anchorID && item.index === parsed.sectionIndex) ||
    sections.find((item) => item.anchorID === parsed.anchorID) ||
    sections.find((item) => item.index === parsed.sectionIndex) ||
    null
  );
}
function darkPage() {
  return READING_THEMES[document.body.dataset.theme || "original"].isDark;
}
function paint(highlight, ignoreHint) {
  highlights.set(highlight.id, highlight);
  const marks = document.getElementById("marks");
  const wrap = document.getElementById("article-wrap");
  const selector = '[data-id="' + escapeAttrValue(highlight.id) + '"]';
  marks.querySelectorAll(selector).forEach((node) => node.remove());
  const hinted = !ignoreHint ? sectionForHint(highlight.cfi) : null;
  const candidates = hinted ? [hinted] : sections;
  const box = wrap.getBoundingClientRect();
  let painted = 0;
  for (const section of candidates) {
    const span = findQuoteSpan(section.text, highlight.quote, highlight.prefix, highlight.suffix);
    if (!span) continue;
    const range = mdRangeFromIndexes(section.element, span.start, span.end);
    if (!range) continue;
    for (const rect of markRects(highlight, range.getClientRects())) {
      const mark = document.createElement("div");
      mark.className = "mark";
      mark.dataset.id = highlight.id;
      mark.style.left = (rect.left - box.left) + "px";
      mark.style.top = (rect.top - box.top) + "px";
      mark.style.width = rect.width + "px";
      mark.style.height = rect.height + "px";
      decorateMark(mark, highlight, darkPage());
      marks.append(mark);
      painted += 1;
    }
    if (painted > 0) break;
  }
  return painted > 0;
}
function repaintAll() {
  refreshPlayback();
  for (const highlight of highlights.values()) paint(highlight, false);
}
function mdHintResolves(highlight) {
  const section = sectionForHint(highlight.cfi);
  if (!section) return false;
  return findQuoteSpan(section.text, highlight.quote, highlight.prefix, highlight.suffix) !== null;
}
function locate(request) {
  for (const section of sections) {
    const span = findQuoteSpan(section.text, request.quote, request.prefix, request.suffix);
    if (!span) continue;
    const before = section.text.slice(0, span.start);
    const after = section.text.slice(span.end);
    const gStart = graphemeParts(before).length;
    const gEnd = gStart + graphemeParts(span.needle).length;
    return {
      type: "located",
      id: request.id,
      found: true,
      cfi: makeMdLoc(section.index, section.anchorID, gStart, gEnd),
      section: section.title || docTitle,
      prefix: lastGraphemes(before, 80),
      suffix: firstGraphemes(after, 80),
      rects: [],
      reason: request.reason || "request",
    };
  }
  return {
    type: "located",
    id: request.id,
    found: false,
    prefix: request.prefix,
    suffix: request.suffix,
    rects: [],
    reason: request.reason || "request",
  };
}
function restoreHighlight(highlight) {
  if (mdHintResolves(highlight) && paint(highlight, false)) return;
  const located = locate(Object.assign({ reason: "restore" }, highlight));
  if (located.found) {
    const updated = Object.assign({}, highlight, {
      cfi: located.cfi,
      section: located.section,
      prefix: located.prefix,
      suffix: located.suffix,
    });
    paint(updated, false);
    emit(located);
  } else {
    paint(highlight, true);
  }
}
function removeHighlight(id) {
  highlights.delete(id);
  document.querySelectorAll('#marks [data-id="' + escapeAttrValue(id) + '"]').forEach((node) => node.remove());
}
const flows = new Map();
function flowOf(section) {
  if (!flows.has(section)) flows.set(section, new ReaderHelp.Flow(section.element, { skip: isExcludedNode }));
  return flows.get(section);
}
// Find wraps the words it matches, and a diagram can replace its source.
function textMoved() {
  indexedRoot = null;
  for (const flow of flows.values()) flow.read();
}
let openings = [];
const movingMarks = new ReaderHelp.MovingMarks(document.getElementById("marks"));
const help = new ReaderHelp.Help({
  closed: helpClosed,
  parent: document.body,
  scroller: document.scrollingElement || document.documentElement,
  covered: () => room,
  column(flow) {
    const { left, right } = flow.root.getBoundingClientRect();
    return { left, right };
  },
  aside(distance) {
    document.getElementById("article-wrap").style.left = distance ? -distance + "px" : "";
  },
  flowAt(element) {
    if (isExcludedNode(element)) return null;
    const host = element.closest("section[data-section-index]");
    const section = sections.find((item) => item.element === host);
    return section ? flowOf(section) : null;
  },
  place({ flow, start, end }) {
    const section = sections.find((item) => item.element === flow.root);
    const from = flow.toPlain(start);
    const first = graphemeParts(flow.plain.slice(0, from)).length;
    const last = first + graphemeParts(flow.plain.slice(from, flow.toPlain(end))).length;
    return {
      cfi: makeMdLoc(section.index, section.anchorID, first, last), section: section.title || docTitle,
      markdownSection: section.index, offset: from, rects: [],
    };
  },
  find(id) {
    const item = highlights.get(id);
    for (const section of item ? [sectionForHint(item.cfi), ...sections] : []) {
      const span = section && findQuoteSpan(section.text, item.quote, item.prefix, item.suffix);
      const flow = span && flowOf(section);
      if (flow) return { flow, start: flow.fromPlain(span.start), end: flow.fromPlain(span.end, true) };
    }
    return null;
  },
  search(quote) {
    const here = currentMarkdownSection().index;
    for (const section of sections) {
      if (Math.abs(section.index - here) > 1) continue;
      const flow = flowOf(section);
      const span = flow.find(quote, { start: 0, end: flow.text.length });
      if (span) return { flow, ...span };
    }
    return null;
  },
  open(flow, index, last) {
    indexedRoot = null;
    return ReaderHelp.openProse(flow, index, last);
  },
  moved(now, settled) {
    indexedRoot = null;
    openings = now;
    movingMarks.move(now, settled);
    if (settled) repaintAll();
  },
  tap(x, y, target) {
    const id = highlightIdAtPoint(x, y);
    if (id) emit({ type: "open-highlight", id });
    else if (!target?.closest("a, button, summary, input")) emit({ type: "tap-center" });
  },
  emit,
});
help.watch(document);
// Where the page would be scrolled to if no help were open on it.
function readingOffset(value) {
  return openings.reduce((sum, opening) => sum - Math.min(opening.height, Math.max(0, value - opening.top)), value);
}
function sectionAtScroll(y) {
  const threshold = room.top + 80 + y - window.scrollY;
  let active = sections[0];
  for (const section of sections) {
    if (section.element.getBoundingClientRect().top <= threshold) active = section;
    else break;
  }
  return active;
}
function currentMarkdownSection() {
  if (sections.length === 0) return { index: 0, anchorID: "md-preamble", title: docTitle };
  // Near the end of a file scrollIntoView can leave the previous heading at the top.
  if (sectionJump && sectionJump.y === window.scrollY) return sectionJump.section;
  sectionJump = null;
  return sectionAtScroll(window.scrollY);
}
function scrollProgression() {
  const max = Math.max(0, document.documentElement.scrollHeight - openings.reduce((sum, opening) => sum + opening.height, 0) - window.innerHeight);
  if (max <= 0) return 0;
  return Math.min(1, Math.max(0, readingOffset(window.scrollY) / max));
}
function emitMarkdownLocation(force) {
  const section = currentMarkdownSection();
  const anchor = makeMdLoc(section.index, section.anchorID);
  const progression = Math.round(scrollProgression() * 1000) / 1000;
  const key = anchor + "|" + progression;
  if (!force && key === lastEmittedKey) return;
  lastEmittedKey = key;
  emit({
    type: "location",
    format: "markdown",
    anchor,
    section: section.title || docTitle,
    progression,
  });
  restAt(markdownPlaybackStart);
}
function onScroll() {
  restAt(markdownPlaybackStart);
  if (scrollRaf) return;
  scrollRaf = requestAnimationFrame(() => {
    scrollRaf = 0;
    emitMarkdownLocation(false);
    if (passage?.spotlight) updateSpotlightVeils(document, true, passage.range.getClientRects());
  });
}
function gotoMarkdown(anchor, progression, restoreScroll = false) {
  sectionJump = null;
  let targetEl = null;
  if (anchor) {
    const section = sectionForHint(anchor);
    if (section) targetEl = section.element;
    else targetEl = document.getElementById(anchor);
  }
  // A section may be many screens long. Use this device's position only if
  // layout changes haven't moved that fraction into another section.
  const max = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
  const y = Number.isFinite(progression) ? Math.round(Math.min(1, Math.max(0, progression)) * max) : null;
  if (y !== null && (!targetEl || (restoreScroll && sectionAtScroll(y)?.element === targetEl))) {
    window.scrollTo(0, y);
  } else if (targetEl) {
    targetEl.scrollIntoView();
    const section = sections.find((s) => s.element.contains(targetEl));
    if (section) sectionJump = { section, y: window.scrollY };
  }
  emitMarkdownLocation(true);
}
function selectQuoteMarkdown(request) {
  const quote = typeof request.quote === "string" ? request.quote : "";
  if (!quote.trim()) return;
  const prefix = typeof request.prefix === "string" ? request.prefix : "";
  const suffix = typeof request.suffix === "string" ? request.suffix : "";
  const target = Number.isInteger(request.occurrence) && request.occurrence > 0 ? request.occurrence : 1;
  let seen = 0;
  for (const section of sections) {
    const matches = findQuoteOccurrences(section.text, quote, prefix, suffix);
    if (seen + matches.length < target) {
      seen += matches.length;
      continue;
    }
    const index = matches[target - seen - 1];
    section.element.scrollIntoView();
    emitMarkdownLocation(true);
    const flow = flowOf(section);
    help.select({ flow, start: flow.fromPlain(index), end: flow.fromPlain(index + quote.length, true) });
    return;
  }
  emit({ type: "error", message: "select-quote: quote not found" });
}

/* Offline Mermaid renderer (lazy-loaded only when figures exist) */
function mermaidFigures() {
  return [...document.querySelectorAll("#reader-md-article figure.md-mermaid")];
}
function mermaidSourceOf(figure) {
  return figure.querySelector(":scope > .md-mermaid-source");
}
function loadMermaid() {
  if (window.mermaid) return Promise.resolve(window.mermaid);
  if (!mermaidLoader) {
    mermaidLoader = new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = MERMAID_URL;
      script.onload = () => (window.mermaid ? resolve(window.mermaid) : reject(new Error("The diagram renderer did not start.")));
      script.onerror = () => reject(new Error("The diagram renderer is missing from Reader."));
      document.head.appendChild(script);
    }).catch((error) => {
      mermaidLoader = null;
      throw error;
    });
  }
  return mermaidLoader;
}
function cssHex(style, name, fallback) {
  const value = style.getPropertyValue(name).trim();
  return /^#[0-9a-f]{6}$/i.test(value) ? value : fallback;
}
function mermaidConfig() {
  const style = getComputedStyle(document.body);
  const bg = cssHex(style, "--bg", "#ffffff");
  const fg = cssHex(style, "--fg", "#1c1c1e");
  const muted = cssHex(style, "--fg-muted", "#636366");
  const surface = cssHex(style, "--surface", "#f5f5f7");
  const raised = cssHex(style, "--surface-elev", "#efeff2");
  const rgb = parseInt(bg.slice(1), 16);
  const darkMode = 0.299 * ((rgb >> 16) & 255) + 0.587 * ((rgb >> 8) & 255) + 0.114 * (rgb & 255) < 128;
  const fontFamily = style.fontFamily;
  const fontSize = style.fontSize;
  return {
    startOnLoad: false,
    securityLevel: "strict",
    suppressErrorRendering: true,
    secure: MERMAID_SECURE,
    theme: "base",
    darkMode,
    fontFamily,
    themeVariables: {
      darkMode, fontFamily, fontSize, background: bg, textColor: fg, titleColor: fg, lineColor: muted,
      primaryColor: raised, primaryTextColor: fg, primaryBorderColor: muted,
      secondaryColor: surface, secondaryTextColor: fg, secondaryBorderColor: muted,
      tertiaryColor: surface, tertiaryTextColor: fg, tertiaryBorderColor: muted,
      mainBkg: raised, nodeBorder: muted, nodeTextColor: fg, clusterBkg: surface, clusterBorder: muted, edgeLabelBackground: bg,
      noteBkgColor: surface, noteTextColor: fg, noteBorderColor: muted,
      actorBkg: raised, actorBorder: muted, actorTextColor: fg, actorLineColor: muted, signalColor: fg, signalTextColor: fg,
      labelBoxBkgColor: raised, labelBoxBorderColor: muted, labelTextColor: fg, loopTextColor: fg,
      activationBkgColor: surface, activationBorderColor: muted, sequenceNumberColor: bg,
    },
  };
}
function setMermaidSourceShown(figure, shown) {
  figure.classList.toggle("is-source-shown", shown);
  const source = mermaidSourceOf(figure);
  if (source) source.hidden = figure.dataset.mermaid === "rendered" && !shown;
  const toggle = figure.querySelector(":scope > .md-mermaid-tools > button");
  if (toggle) {
    toggle.setAttribute("aria-pressed", String(shown));
    toggle.setAttribute("aria-label", shown ? "Hide diagram source" : "Show diagram source");
  }
  repaintAll();
}
function ensureMermaidTools(figure) {
  let bar = figure.querySelector(":scope > .md-mermaid-tools");
  if (bar) return bar;
  bar = document.createElement("div");
  bar.className = "md-mermaid-tools";
  bar.dataset.mdExclude = "true";
  const toggle = document.createElement("button");
  toggle.type = "button";
  toggle.className = "md-mermaid-toggle";
  toggle.addEventListener("click", () => setMermaidSourceShown(figure, !figure.classList.contains("is-source-shown")));
  bar.appendChild(toggle);
  figure.insertBefore(bar, figure.firstChild);
  return bar;
}
function showMermaidDiagram(figure, svg) {
  let host = figure.querySelector(":scope > .md-mermaid-diagram");
  if (!host) {
    host = document.createElement("div");
    host.className = "md-mermaid-diagram";
    host.setAttribute("role", "img");
    host.setAttribute("aria-label", "Diagram");
    host.attachShadow({ mode: "open" });
    figure.insertBefore(host, mermaidSourceOf(figure));
  }
  host.shadowRoot.innerHTML = "<style>" + MERMAID_SHADOW_CSS + "</style>" + svg;
  const graphic = host.shadowRoot.querySelector("svg");
  const box = graphic && graphic.viewBox && graphic.viewBox.baseVal;
  if (box && box.width > 0) {
    const width = Math.ceil(box.width);
    graphic.setAttribute("width", String(width));
    graphic.removeAttribute("height");
    graphic.style.maxWidth = "max(100%, " + Math.ceil(width * MERMAID_MIN_FIT) + "px)";
  }
  const notice = figure.querySelector(":scope > .md-mermaid-error");
  if (notice) notice.remove();
  figure.dataset.mermaid = "rendered";
  ensureMermaidTools(figure);
  setMermaidSourceShown(figure, figure.classList.contains("is-source-shown"));
}
function showMermaidError(figure, error) {
  for (const stale of figure.querySelectorAll(":scope > .md-mermaid-diagram, :scope > .md-mermaid-tools")) stale.remove();
  figure.dataset.mermaid = "error";
  figure.classList.remove("is-source-shown");
  const source = mermaidSourceOf(figure);
  if (source) source.hidden = false;
  let notice = figure.querySelector(":scope > .md-mermaid-error");
  if (!notice) {
    notice = document.createElement("div");
    notice.className = "md-mermaid-error";
    notice.setAttribute("role", "note");
    figure.insertBefore(notice, source);
  }
  const first = String((error && error.message) || error || "").split("\\n").map((line) => line.trim()).find(Boolean) || "Mermaid could not read it.";
  const cleaned = first.replace(/:$/, "");
  const message = cleaned.length > 160 ? cleaned.slice(0, 159) + "…" : cleaned;
  notice.dataset.message = message;
  notice.setAttribute("aria-label", "Diagram could not be rendered: " + message);
}
function removeMermaidScratch(id) {
  for (const name of [id, "d" + id]) {
    const node = document.getElementById(name);
    if (node && !node.closest("#reader-md-article")) node.remove();
  }
}
async function renderMermaidPass() {
  const settings = mermaidConfig();
  const key = JSON.stringify(settings);
  const pending = mermaidFigures().filter((figure) => figure.__readerMermaidKey !== key);
  if (!pending.length) return;
  let mermaid;
  try {
    mermaid = await loadMermaid();
  } catch (error) {
    pending.forEach((figure) => {
      showMermaidError(figure, error);
      figure.__readerMermaidKey = key;
    });
    return;
  }
  mermaid.initialize(settings);
  for (const figure of pending) {
    if (!figure.isConnected) continue;
    const code = figure.querySelector(":scope > .md-mermaid-source > code");
    const id = "ReaderMermaid" + (++mermaidCounter);
    try {
      const result = await mermaid.render(id, code ? code.textContent : "");
      if (figure.isConnected) showMermaidDiagram(figure, result.svg);
    } catch (error) {
      if (figure.isConnected) showMermaidError(figure, error);
    } finally {
      removeMermaidScratch(id);
    }
    figure.__readerMermaidKey = key;
  }
  textMoved();
  repaintAll();
}
function renderMermaid() {
  if (mermaidRunning) {
    mermaidAgain = true;
    return mermaidRunning;
  }
  if (!document.querySelector("#reader-md-article figure.md-mermaid")) return Promise.resolve();
  mermaidRunning = (async () => {
    do {
      mermaidAgain = false;
      await renderMermaidPass();
    } while (mermaidAgain);
    mermaidRunning = null;
  })();
  return mermaidRunning;
}

function applyMdAppearance(app) {
  if (!app) return;
  document.body.dataset.theme = app.theme || "original";
  const theme = READING_THEMES[app.theme] || READING_THEMES.original;
  help.setColors({ background: theme.background, ink: theme.ink, dark: theme.isDark });
  const root = document.documentElement.style;
  root.setProperty("--md-font", FONT_STACKS[app.font] || READING_SERIF);
  root.setProperty("--md-scale", String(app.fontScale || 1));
  root.setProperty("--md-lh", String(LINE_HEIGHTS[app.lineSpacing] || 1.6));
  root.setProperty("--md-margin", (MARGINS_PX[app.margins] || 18) + "px");
  root.setProperty("--md-align", app.justify ? "justify" : "left");
  requestAnimationFrame(() => {
    repaintAll();
    help.refresh();
  });
  void renderMermaid();
}
function clearMdFind() {
  const article = document.getElementById("reader-md-article");
  article.querySelectorAll("mark.reader-find").forEach((mark) => {
    const parent = mark.parentNode;
    if (!parent) return;
    while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
    parent.removeChild(mark);
    parent.normalize();
  });
  findMarks = [];
  findIndex = -1;
  textMoved();
}
function focusMdFind(nextIdx, query) {
  if (!findMarks.length) return;
  findIndex = ((nextIdx % findMarks.length) + findMarks.length) % findMarks.length;
  findMarks.forEach((m, i) => m.classList.toggle("active", i === findIndex));
  findMarks[findIndex].scrollIntoView({ behavior: "smooth", block: "center" });
  emit({ type: "find-result", query: query || "", total: findMarks.length, active: findIndex + 1 });
}
function runMdFind(query) {
  clearMdFind();
  lastFindQuery = String(query || "").trim();
  if (!lastFindQuery) {
    emit({ type: "find-result", query: "", total: 0, active: 0 });
    return;
  }
  const lower = lastFindQuery.toLowerCase();
  const article = document.getElementById("reader-md-article");
  const walker = document.createTreeWalker(article, NodeFilter.SHOW_TEXT);
  const nodes = [];
  let node;
  while ((node = walker.nextNode())) {
    if (!isExcludedNode(node)) nodes.push(node);
  }
  for (const textNode of nodes) {
    let current = textNode;
    let val = current.nodeValue || "";
    let idx = val.toLowerCase().indexOf(lower);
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
  textMoved();
  if (findMarks.length > 0) focusMdFind(0, lastFindQuery);
  else emit({ type: "find-result", query: lastFindQuery, total: 0, active: 0 });
}

${HTML_ARTICLE_SCRIPT}

function openArticle(content, title, startAnchor, startProgression) {
  const openStartedAt = perfNow();
  stopPacer(false);
  help.close();
  clearMdFind();
  docTitle = title || "Markdown";
  document.title = docTitle;
  lastEmittedKey = "";
  sectionJump = null;
  const article = document.getElementById("reader-md-article");
  if (typeof content === "string") article.innerHTML = content;
  else article.replaceChildren(content);
  document.getElementById("marks").replaceChildren();
  // Give a short chapter number immediately before a major heading a distinct
  // typographic role. Never insert labels or change the book's text.
  for (const heading of article.querySelectorAll("section > h1:first-child")) {
    const label = heading.parentElement.previousElementSibling?.lastElementChild;
    if (label?.matches("p") && /^(chapter|part|book) +([ivxlcdm]+|[0-9]+)$/i.test(label.textContent.trim())) {
      label.classList.add("chapter-label");
      heading.parentElement.classList.add("chapter-opening");
    }
  }
  flows.clear();
  sections.length = 0;
  const slices = [];
  for (const element of article.querySelectorAll(":scope > section[data-section-index]")) {
    const index = Number(element.dataset.sectionIndex || "0");
    const anchorID = element.dataset.anchor || "md-preamble";
    const sectionTitle = element.dataset.sectionTitle || docTitle;
    const text = mdPlainText(element);
    sections.push({ index, anchorID, title: sectionTitle, element, text });
    slices.push({ markdownSection: index, anchorID, section: sectionTitle, text });
  }
  emit({
    type: "perf",
    mark: "open-to-first-render",
    format: "markdown",
    durationMs: Math.max(0, perfNow() - openStartedAt),
    sectionCount: sections.length,
  });
  emit({ type: "corpus", slices });
  if (!listenersBound) {
    listenersBound = true;
    window.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("resize", () => requestAnimationFrame(repaintAll));
    article.addEventListener("load", () => requestAnimationFrame(repaintAll), true);
    document.addEventListener("toggle", () => requestAnimationFrame(repaintAll), true);
  }
  if (startAnchor || typeof startProgression === "number") gotoMarkdown(startAnchor, startProgression);
  else emitMarkdownLocation(true);
  void renderMermaid();
}

window.__hostMessage = async (raw) => {
  const message = JSON.parse(raw);
  try {
    if (message.type === "open-html") {
      const { article, title } = htmlArticle(message.source, message.title);
      openArticle(article, title, message.anchor, message.progression);
    }
    else if (message.type === "open-markdown") openArticle(message.html, message.title, message.anchor, message.progression);
    else if (message.type === "help") help.show(message.view, message.saved);
    else if (message.type === "glow") help.glow(message.id);
    else if (message.type === "hide-echoes") hideEchoes(message.hidden);
    else if (message.type === "restore") message.highlights.forEach(restoreHighlight);
    else if (message.type === "paint") paint(message.highlight, false);
    else if (message.type === "remove") removeHighlight(message.id);
    else if (message.type === "locate") emit(locate(Object.assign({ reason: "request" }, message)));
    else if (message.type === "select-quote") selectQuoteMarkdown(message);
    else if (message.type === "goto") {
      gotoMarkdown(
        message.anchor || message.anchorId || message.cfi,
        typeof message.progression === "number" ? message.progression : message.scrollFraction,
        message.restoreScroll === true,
      );
    }
    else if (message.type === "set-room") setRoom(message);
    else if (message.type === "set-appearance") applyMdAppearance(message.appearance);
    else if (message.type === "find") {
      runMdFind(message.query);
      refreshPlayback();
    }
    else if (message.type === "find-step") focusMdFind(findIndex + (message.direction === "prev" ? -1 : 1), lastFindQuery);
    else if (message.type === "find-clear") {
      clearMdFind();
      refreshPlayback();
      emit({ type: "find-result", query: "", total: 0, active: 0 });
    }
    else if (message.type === "tts-position") emit({ type: "tts-position", ...markdownPlaybackStart() });
    else if (message.type === "tts-follow") followMarkdown(message);
    else if (message.type === "tts-explain") {
      const section = sections.find((s) => s.index === message.markdownSection);
      const range = section && playbackRange(section.element, message.start, message.end, isExcludedNode);
      if (!range) return;
      revealPassage(range.getBoundingClientRect());
      help.explain(flowOf(section), range);
    }
    else if (message.type === "reveal") {
      const section = sections.find((s) => s.index === message.markdownSection);
      const range = section && playbackRange(section.element, message.start, message.end, isExcludedNode);
      if (!range) return;
      revealPassage(range.getBoundingClientRect());
      help.point(flowOf(section), range);
    }
    else if (message.type === "tts-stop") clearPassage();
    else handlePacerMessage(message);
  } catch (error) {
    emit({ type: "error", message: String((error && error.message) || error) });
  }
};
emit({ type: "ready", format: "markdown" });
</script>
</body>
</html>`;
}
