import Foundation
import ReaderCore

/// The page-side half of Read Aloud for EPUB and Markdown.
///
/// Nothing here edits the article DOM. Text is read through a per-section table
/// of `{ node, start, end }` entries, and the sentence and word are painted as
/// absolutely positioned rects in a pointer-transparent layer outside the article.
///
/// The CSS Custom Highlight API is deliberately not used: WebKit can leave old
/// paint behind when a highlight is removed or replaced (bugs 266250, 259897,
/// 307491). Removing an element always repaints what it covered.
enum WebTTSScript {
    /// Highlight colors for the four themes, SPEC.md Part 2 §3. They are washes
    /// of the text's own ink, so they stay apart from highlights, notes, the tutor and the selection. `data-tts-theme` is set on `<html>` by `readerTTSSetTheme`.
    static let css = #"""
    #reader-tts-layer { position: absolute; left: 0; top: 0; width: 0; height: 0; margin: 0; padding: 0; pointer-events: none; -webkit-user-select: none; z-index: 2147483000; }
    #reader-tts-layer div { position: absolute; margin: 0; padding: 0; border-radius: 3px; pointer-events: none; background: var(--tts-sentence-bg, rgba(55, 53, 47, 0.07)); }
    #reader-tts-layer div.word { background: var(--tts-word-bg, rgba(55, 53, 47, 0.20)); }
    #reader-tts-spotlight { position: fixed; inset: 0; margin: 0; padding: 0; pointer-events: none; -webkit-user-select: none; z-index: 2147482999; }
    #reader-tts-spotlight .veil { position: fixed; left: 0; right: 0; pointer-events: none; background: var(--tts-spotlight-bg, rgba(15, 18, 30, 0.34)); transition: top 0.12s ease, height 0.12s ease; }
    @media (prefers-color-scheme: dark) {
      :root[data-tts-theme="original"] { --tts-sentence-bg: rgba(255, 255, 255, 0.08); --tts-word-bg: rgba(255, 255, 255, 0.22); --tts-spotlight-bg: rgba(0, 0, 0, 0.48); }
    }
    :root[data-tts-theme="paper"] { --tts-sentence-bg: rgba(43, 33, 24, 0.07); --tts-word-bg: rgba(43, 33, 24, 0.20); --tts-spotlight-bg: rgba(32, 24, 16, 0.34); }
    :root[data-tts-theme="quiet"] { --tts-sentence-bg: rgba(55, 53, 47, 0.07); --tts-word-bg: rgba(55, 53, 47, 0.20); --tts-spotlight-bg: rgba(15, 18, 30, 0.34); }
    :root[data-tts-theme="night"] { --tts-sentence-bg: rgba(255, 255, 255, 0.08); --tts-word-bg: rgba(255, 255, 255, 0.22); --tts-spotlight-bg: rgba(0, 0, 0, 0.50); }
    """#

    /// The script text, with the highlight CSS and the follow-scroll spring embedded.
    static var source: String {
        let cssData = (try? JSONEncoder().encode(css)) ?? Data("\"\"".utf8)
        return body
            .replacingOccurrences(of: "style.textContent = TTS_CSS;", with: "style.textContent = " + String(decoding: cssData, as: UTF8.self) + ";")
            .replacingOccurrences(of: "TTS_SCROLL_SPRING", with: springSource)
    }

    private static let body = #"""
    (function () {
      if (window.readerTTSExtractSections) return;

      const EXCLUDE = '[data-tts-exclude="true"], .reader-glyph, .reader-note-pill, .reader-margin-note, #reader-margin-layer, .reader-copy-btn, .reader-copy, script, style, noscript, template, title, [hidden], [aria-hidden="true"], svg, rt, rp, [epub\\:type~="noteref"], [epub\\:type~="pagebreak"], [epub\\:type~="footnote"], [role="doc-pagebreak"]';
      const BLOCKS = new Set(["address", "article", "aside", "blockquote", "dd", "details", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre", "section", "summary", "table", "td", "th", "tr", "ul"]);
      const SECTIONS = "section[data-tts-section], section[id^='spine-']";

      // sectionIndex -> { el, text, table: [{ node, start, end, atomic? }], stale }
      const cache = new Map();
      // The text each section had when Swift planned it. A later mismatch means the DOM drifted.
      const planned = new Map();
      let last = null;
      let active = null;
      // The line follow-text last decided about, so a line is scrolled to once.
      let handledLine = null;
      let bottomInset = 0;
      let spotlightEnabled = false;
      // How each element was read when Swift planned the text, so that opening a
      // <details> mid-session does not shift offsets. Replaced on every new plan.
      let decisions = new WeakMap();

      window.__readerTTSActive = false;
      window.__readerTTSProgrammaticUntil = 0;

      const style = document.createElement("style");
      style.id = "reader-tts-style";
      style.textContent = TTS_CSS;
      document.head.appendChild(style);

      window.readerTTSSetTheme = function (theme) {
        document.documentElement.dataset.ttsTheme = ["original", "paper", "quiet", "night"].includes(theme) ? theme : "original";
        // Set after every restyle, which can move the text under the painted rects.
        scheduleRepaint();
      };

      function post(message) {
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.reader) window.webkit.messageHandlers.reader.postMessage(message);
      }

      function sectionIndex(el) {
        const raw = el.dataset.ttsSection !== undefined ? el.dataset.ttsSection : el.dataset.index;
        const value = Number(raw);
        return Number.isFinite(value) ? value : 0;
      }

      function sections() { return [...document.querySelectorAll(SECTIONS)]; }

      // "skip", "summary" (a collapsed <details>), or "walk". Stylesheets are consulted only
      // when the whole document is in this page: single and two-page EPUB also plan
      // detached markup, which has no styles, and the two must produce the same text.
      function modeOf(el) {
        let mode = decisions.get(el);
        if (mode !== undefined) return mode;
        const hidden = style => !!style && (style.display === "none" || style.visibility === "hidden");
        if (hidden(el.style) || (window.__readerTTSComputedVisibility && el.isConnected && hidden(getComputedStyle(el)))) mode = "skip";
        else mode = el.localName === "details" && !el.open ? "summary" : "walk";
        decisions.set(el, mode);
        return mode;
      }

      function spokenMath(math) {
        const spoken = math.getAttribute("data-tts-spoken");
        if (spoken !== null) return spoken;
        // Annotations repeat the formula as TeX or content MathML.
        const copy = math.cloneNode(true);
        copy.querySelectorAll("annotation, annotation-xml").forEach(node => node.remove());
        return (copy.textContent || "").replace(/\s+/g, " ").trim();
      }

      // Block edges and <br> become one newline; the planner ends a sentence at each.
      function walk(root, items, pre) {
        for (let child = root.firstChild; child; child = child.nextSibling) visit(child, items, pre);
      }

      function visit(child, items, pre) {
        if (child.nodeType === 3) { items.push({ node: child, pre }); return; }
        if (child.nodeType !== 1 || child.matches(EXCLUDE)) return;
        const mode = modeOf(child);
        if (mode === "skip") return;
        const name = child.localName;
        if (name === "br") { items.push({ brk: true }); return; }
        if (name === "math") {
          const display = child.getAttribute("display") === "block";
          if (display) items.push({ brk: true });
          items.push({ node: child, spoken: spokenMath(child) });
          if (display) items.push({ brk: true });
          return;
        }
        const block = BLOCKS.has(name);
        if (block) items.push({ brk: true });
        if (mode === "summary") {
          [...child.children].filter(el => el.localName === "summary").forEach(el => visit(el, items, pre));
        } else walk(child, items, pre || name === "pre");
        if (block) items.push({ brk: true });
      }

      function build(root) {
        const items = [];
        walk(root, items, false);
        let text = "";
        const table = [];
        for (const item of items) {
          if (item.brk) { if (text.length && !text.endsWith("\n")) text += "\n"; continue; }
          // Source line wraps are spaces, not sentence ends, except in <pre>, where each line
          // is its own. Both keep the length, so offsets stay 1:1 with the node.
          let value = item.spoken;
          if (value === undefined) value = item.pre ? item.node.nodeValue || "" : (item.node.nodeValue || "").replace(/[\r\n]/g, " ");
          if (!value) continue;
          table.push({ node: item.node, start: text.length, end: text.length + value.length, atomic: item.spoken !== undefined });
          text += value;
        }
        return { text, table };
      }

      function entryIsLive(entry) {
        return entry.node.isConnected && (entry.atomic || (entry.node.nodeValue || "").length === entry.end - entry.start);
      }

      function dataFor(index) {
        let data = cache.get(index);
        if (data && data.el.isConnected && data.table.every(entryIsLive)) return data;
        cache.delete(index);
        const el = sections().find(section => sectionIndex(section) === index);
        if (!el) return null;
        const built = build(el);
        data = { el, text: built.text, table: built.table, stale: planned.has(index) && planned.get(index) !== built.text };
        cache.set(index, data);
        return data;
      }

      window.readerTTSExtractSections = function (extra) {
        decisions = new WeakMap();
        const out = new Map();
        for (const el of sections()) {
          const index = sectionIndex(el);
          const built = build(el);
          cache.set(index, { el, text: built.text, table: built.table, stale: false });
          planned.set(index, built.text);
          out.set(index, { index, text: built.text });
        }
        // Spine items that are not in this page (single and two-page EPUB) are parsed detached.
        (extra || []).forEach(item => {
          if (out.has(item.index)) return;
          const doc = new DOMParser().parseFromString("<!doctype html><body><section>" + item.html + "</section>", "text/html");
          const built = build(doc.querySelector("section"));
          planned.set(item.index, built.text);
          out.set(item.index, { index: item.index, text: built.text });
        });
        return [...out.values()].sort((a, b) => a.index - b.index);
      };

      function rangeFor(data, start, length) {
        if (!(length > 0) || !data.table.length || start < 0 || start >= data.text.length) return null;
        const table = data.table;
        const end = start + length;
        let lo = 0, hi = table.length - 1, first = -1;
        while (lo <= hi) {
          const mid = (lo + hi) >> 1;
          if (table[mid].end > start) { first = mid; hi = mid - 1; } else lo = mid + 1;
        }
        if (first < 0) return null;
        let lastIndex = -1;
        lo = first; hi = table.length - 1;
        while (lo <= hi) {
          const mid = (lo + hi) >> 1;
          if (table[mid].start < end) { lastIndex = mid; lo = mid + 1; } else hi = mid - 1;
        }
        if (lastIndex < first) return null;
        const a = table[first], b = table[lastIndex];
        try {
          const range = document.createRange();
          if (a.atomic) range.setStartBefore(a.node); else range.setStart(a.node, Math.max(start, a.start) - a.start);
          if (b.atomic) range.setEndAfter(b.node); else range.setEnd(b.node, Math.min(end, b.end) - b.start);
          return range;
        } catch (error) {
          return null;
        }
      }

      function lineRect(range) {
        if (!range) return null;
        for (const rect of range.getClientRects()) {
          if (rect.width > 0 && rect.height > 0) return rect;
        }
        const box = range.getBoundingClientRect();
        return box && (box.width > 0 || box.height > 0) ? box : null;
      }

      // The bounding box of a long sentence is taller than a line, so use its first one.
      // A word without a rect keeps the last anchor; only a jump settles for the sentence.
      function anchorRect(a, intent) {
        if (a.wordRange) {
          const word = lineRect(a.wordRange);
          if (word) return word;
        }
        if (a.hasWord && intent !== "recenter") return null;
        return a.sentRange ? (a.sentRange.getClientRects()[0] || lineRect(a.sentRange)) : null;
      }

      TTS_SCROLL_SPRING

      function parentOf(node) { return node.nodeType === 1 ? node : node.parentElement; }

      // Brings `rect` into view inside wide tables and code blocks that scroll sideways.
      function revealInContainers(range, rect) {
        let moved = false, left = rect.left, right = rect.right;
        for (let el = parentOf(range.startContainer); el && el !== document.body && el !== document.documentElement; el = el.parentElement) {
          if (el.scrollWidth <= el.clientWidth + 1 || !/auto|scroll/.test(getComputedStyle(el).overflowX)) continue;
          const edge = el.getBoundingClientRect().left + el.clientLeft;
          if (left >= edge && right <= edge + el.clientWidth) continue;
          window.__readerTTSProgrammaticUntil = performance.now() + 600;
          const before = el.scrollLeft;
          el.scrollLeft += left - edge - 24;
          left -= el.scrollLeft - before;
          right -= el.scrollLeft - before;
          moved = true;
        }
        return moved;
      }

      function reveal(a, intent, smooth) {
        if (!a || (intent !== "follow" && intent !== "recenter")) return false;
        // Text must not move underneath a held mouse button.
        if (intent === "follow" && window.__readerTTSPointerDown) return true;
        let rect = anchorRect(a, intent);
        if (!rect) return false;
        const range = a.wordRange || a.sentRange;
        if (range && revealInContainers(range, rect)) rect = anchorRect(a, intent) || rect;
        const line = { section: a.section, mid: window.scrollY + rect.top + rect.height / 2, height: rect.height };
        // A line at the same height in an off-screen column is a different line.
        if (intent === "follow" && handledLine && handledLine.section === line.section
            && rect.left >= 0 && rect.right <= window.innerWidth
            && Math.abs(handledLine.mid - line.mid) <= (handledLine.height + line.height) * FOLLOW.sameLineOverlapFactor) return true;
        handledLine = line;

        const doc = document.scrollingElement || document.documentElement;
        const height = window.innerHeight;
        const offX = doc.scrollWidth > window.innerWidth + 4 && (rect.left < 0 || rect.right > window.innerWidth);
        const left = offX ? Math.max(0, window.scrollX + rect.left - 24) : window.scrollX;
        // Two-page EPUB flows into columns one screen tall, so a visible line stays where it is.
        const md = document.querySelector("#reader-md-article, #reader-html-article");
        const columns = [document.body, md].some(el => el && getComputedStyle(el).columnCount !== "auto");
        const visible = rect.top >= 0 && rect.bottom <= height - bottomInset;
        const usable = height - bottomInset > 0 ? height - bottomInset : height;
        const anchorY = Math.max(usable * FOLLOW.eyeLevelFraction, FOLLOW.minTopMargin + line.height * 0.5);
        const maxY = Math.max(0, doc.scrollHeight - height);
        const top = (columns && visible) ? window.scrollY : Math.min(maxY, Math.max(0, line.mid - anchorY));
        if (Math.abs(top - window.scrollY) <= FOLLOW.settleTolerance && Math.abs(left - window.scrollX) <= FOLLOW.settleTolerance) return true;
        glideTo(top, left, intent, smooth, height);
        return true;
      }

      // The part of `rect` that its clipping or scrolling ancestors leave visible, or null.
      function clip(rect, node, boxes) {
        let left = rect.left, right = rect.right;
        for (let el = parentOf(node); el && el !== document.body && el !== document.documentElement; el = el.parentElement) {
          let box = boxes.get(el);
          if (box === undefined) {
            box = null;
            if (el.clientWidth && getComputedStyle(el).overflowX !== "visible") {
              const edge = el.getBoundingClientRect().left + el.clientLeft;
              box = { left: edge, right: edge + el.clientWidth };
            }
            boxes.set(el, box);
          }
          if (box) { left = Math.max(left, box.left); right = Math.min(right, box.right); }
        }
        return right > left ? { left, top: rect.top, width: right - left, height: rect.height } : null;
      }

      // One rect per run of text. A range's own rects would also include those of the
      // elements it spans, which doubles the tint.
      function textRects(range, boxes) {
        const root = range.commonAncestorContainer;
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
        const rects = [];
        const add = (list, node) => {
          for (const rect of list) {
            const visible = rect.width > 0 && rect.height > 0 ? clip(rect, node, boxes) : null;
            if (visible) rects.push(visible);
          }
        };
        let node = root;
        while (node) {
          let skip = false;
          if (node.nodeType === 1 && node !== root && node.matches(EXCLUDE)) skip = true;
          else if (node.nodeType === 1 && node.localName === "math") {
            if (range.intersectsNode(node)) add(node.getClientRects(), node);
            skip = true;
          } else if (node.nodeType === 3 && range.intersectsNode(node)) {
            const part = document.createRange();
            part.setStart(node, node === range.startContainer ? range.startOffset : 0);
            part.setEnd(node, node === range.endContainer ? range.endOffset : node.nodeValue.length);
            if (!part.collapsed) add(part.getClientRects(), node);
          }
          if (skip) {
            // Past this subtree: the next sibling of it or of an ancestor.
            while (walker.currentNode !== root && !walker.nextSibling()) walker.parentNode();
            node = walker.currentNode === root ? null : walker.currentNode;
          } else node = walker.nextNode();
        }
        return rects;
      }

      function paintSpotlight(sentenceRects) {
        let host = document.getElementById("reader-tts-spotlight");
        if (!spotlightEnabled || !sentenceRects || !sentenceRects.length) {
          if (host) host.remove();
          return;
        }
        let minTop = Infinity, maxBottom = -Infinity;
        for (const r of sentenceRects) {
          if (r.top < minTop) minTop = r.top;
          if (r.top + r.height > maxBottom) maxBottom = r.top + r.height;
        }
        if (!Number.isFinite(minTop) || !Number.isFinite(maxBottom)) {
          if (host) host.remove();
          return;
        }
        if (!host) {
          host = document.createElement("div");
          host.id = "reader-tts-spotlight";
          host.dataset.ttsExclude = "true";
          host.setAttribute("aria-hidden", "true");
          const topVeil = document.createElement("div");
          topVeil.className = "veil top";
          const bottomVeil = document.createElement("div");
          bottomVeil.className = "veil bottom";
          host.appendChild(topVeil);
          host.appendChild(bottomVeil);
          document.body.appendChild(host);
        }
        const pad = 14;
        const topHeight = Math.max(0, Math.min(window.innerHeight, minTop - pad));
        const bottomTop = Math.max(0, Math.min(window.innerHeight, maxBottom + pad));
        const topVeil = host.children[0];
        const bottomVeil = host.children[1];
        topVeil.style.top = "0px";
        topVeil.style.height = topHeight + "px";
        bottomVeil.style.top = bottomTop + "px";
        bottomVeil.style.height = Math.max(0, window.innerHeight - bottomTop) + "px";
      }

      // Replaces every painted rect, so nothing from an earlier position can remain.
      function paint(a) {
        let layer = document.getElementById("reader-tts-layer");
        if (!layer) {
          if (!a) { paintSpotlight(null); return; }
          layer = document.createElement("div");
          layer.id = "reader-tts-layer";
          layer.dataset.ttsExclude = "true";
          layer.setAttribute("aria-hidden", "true");
          document.body.appendChild(layer);
        }
        layer.textContent = "";
        if (!a) { paintSpotlight(null); return; }
        // Measured from the layer itself, whatever the page makes its containing block.
        const origin = layer.getBoundingClientRect();
        const boxes = new Map();
        let sentenceRects = [];
        for (const [range, className] of [[a.sentRange, "sentence"], [a.wordRange, "word"]]) {
          if (!range) continue;
          const rects = textRects(range, boxes);
          if (className === "sentence") sentenceRects = rects;
          for (const rect of rects) {
            const box = document.createElement("div");
            box.className = className;
            box.style.cssText = "left:" + (rect.left - origin.left) + "px;top:" + (rect.top - origin.top) + "px;width:" + rect.width + "px;height:" + rect.height + "px";
            layer.appendChild(box);
          }
        }
        paintSpotlight(sentenceRects);
      }

      let repaintQueued = false;
      function scheduleRepaint() {
        if (repaintQueued || !active) return;
        repaintQueued = true;
        requestAnimationFrame(() => {
          repaintQueued = false;
          if (active) paint(active);
        });
      }

      function apply(args, intent) {
        const data = dataFor(args.sectionIndex);
        if (!data || data.stale) {
          // The previous sentence is no longer the active one, so it must not stay painted.
          active = null;
          paint(null);
          return data ? "stale" : "missing";
        }
        active = {
          section: args.sectionIndex,
          hasWord: args.wordLen > 0,
          sentRange: rangeFor(data, args.sentStart, args.sentLen),
          wordRange: args.wordLen > 0 ? rangeFor(data, args.wordStart, args.wordLen) : null
        };
        paint(active);
        reveal(active, intent, true);
        return "ok";
      }

      window.readerTTSHighlight = function (sectionIndex, sentStart, sentLen, wordStart, wordLen, intent) {
        last = { sectionIndex, sentStart, sentLen, wordStart, wordLen };
        return apply(last, intent);
      };

      window.readerTTSSelect = function (sectionIndex, start, length) {
        const data = dataFor(sectionIndex);
        const range = data && !data.stale ? rangeFor(data, start, length) : null;
        if (!range) return false;
        const selection = window.getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
        return true;
      };

      window.readerTTSClear = function () {
        stopSpring();
        last = null;
        active = null;
        handledLine = null;
        spotlightEnabled = false;
        paint(null);
      };

      window.readerTTSSetSpotlight = function (enabled) {
        spotlightEnabled = enabled === true;
        if (active) paint(active); else paintSpotlight(null);
      };

      // Painting or replacing the article rewrites text nodes. Drop the table and repaint.
      window.readerTTSInvalidate = function () {
        cache.clear();
        if (last && apply(last, "none") === "stale") post({ kind: "tts-stale" });
      };

      window.readerTTSReset = function () {
        window.readerTTSClear();
        cache.clear();
        planned.clear();
        decisions = new WeakMap();
      };

      window.readerTTSScrollToActive = function (animated) {
        if (!active) return false;
        return reveal(active, "recenter", animated === true);
      };

      window.readerTTSSetBottomInset = function (px) {
        const isActive = px > 0;
        window.__readerTTSActive = isActive;
        document.documentElement.classList.toggle("reader-listening", isActive);
        syncTTSGestureListeners(isActive);
        if (!isActive) stopSpring();
        bottomInset = Math.max(0, px);
        const style = document.body.style;
        const computed = getComputedStyle(document.body);
        // Two-page EPUB columns are one screen tall, so the padding has to come out of that
        // height (below the top margin) to keep every line above the player.
        const columns = computed.columnCount !== "auto";
        style.boxSizing = px > 0 && columns ? "border-box" : "";
        const padding = columns ? px + 8 + (parseFloat(computed.marginTop) || 0) : px + 40;
        style.paddingBottom = px > 0 ? padding + "px" : "";
        scheduleRepaint();
      };

      const isHigh = code => code >= 0xD800 && code <= 0xDBFF;
      const isLow = code => code >= 0xDC00 && code <= 0xDFFF;
      // `offset`, moved back if it falls between the two halves of a surrogate pair.
      const wholeCharacter = (value, offset) => offset > 0 && isLow(value.charCodeAt(offset)) && isHigh(value.charCodeAt(offset - 1)) ? offset - 1 : offset;

      // The first text on screen, as a section index and an offset into that section's text.
      window.readerTTSViewportStart = function () {
        const probe = 8;
        // Below the top edge and not scrolled off to the left, as earlier columns are.
        const reached = rect => rect.bottom > probe && rect.right > 0;
        const onScreen = rect => reached(rect) && rect.left < window.innerWidth;
        const characterRect = (node, at) => {
          const value = node.nodeValue, from = wholeCharacter(value, at);
          const range = document.createRange();
          range.setStart(node, from);
          range.setEnd(node, Math.min(from + (isHigh(value.charCodeAt(from)) ? 2 : 1), value.length));
          return range.getClientRects()[0] || null;
        };
        for (const el of sections()) {
          if (!reached(el.getBoundingClientRect())) continue;
          const index = sectionIndex(el);
          const data = dataFor(index);
          if (!data) continue;
          for (const entry of data.table) {
            const value = entry.atomic ? "x" : (entry.node.nodeValue || "");
            if (!value.trim()) continue;
            const range = document.createRange();
            if (entry.atomic) range.selectNode(entry.node); else range.selectNodeContents(entry.node);
            if (!onScreen(range.getBoundingClientRect())) continue;
            if (entry.atomic) return { sectionIndex: index, offset: entry.start };
            // Inside a node that wraps, find the first character that is not above or left.
            let lo = 0, hi = value.length;
            while (lo < hi) {
              const mid = (lo + hi) >> 1;
              const rect = characterRect(entry.node, mid);
              if (!rect || reached(rect)) hi = mid; else lo = mid + 1;
            }
            return { sectionIndex: index, offset: entry.start + wholeCharacter(value, Math.min(lo, value.length - 1)) };
          }
        }
        return null;
      };

      // A DOM boundary as a section index and an offset into that section's planned text.
      function positionOf(container, offset) {
        const host = container.nodeType === 1 ? container : container.parentElement;
        const section = host && host.closest ? host.closest(SECTIONS) : null;
        if (!section) return null;
        const index = sectionIndex(section);
        const data = dataFor(index);
        if (!data || data.stale) return null;
        const point = document.createRange();
        point.setStart(container, offset);
        point.collapse(true);
        for (const entry of data.table) {
          // Spoken math has no offsets inside it, so any point in it is its start.
          if (entry.atomic ? entry.node.contains(container) : entry.node === container) {
            return { sectionIndex: index, offset: entry.start + (entry.atomic ? 0 : Math.min(offset, entry.end - entry.start)) };
          }
          // Otherwise the point is in something the voice skips: the next spoken text.
          if (point.comparePoint(entry.node, 0) >= 0) return { sectionIndex: index, offset: entry.start };
        }
        return null;
      }

      window.readerTTSSelectionStart = function () {
        const selection = window.getSelection();
        if (!selection || !selection.rangeCount || selection.isCollapsed) return null;
        const range = selection.getRangeAt(0);
        return positionOf(range.startContainer, range.startOffset);
      };

      function covers(range, x, y) {
        return [...range.getClientRects()].some(r => x >= r.left && x <= r.right && y >= r.top && y <= r.bottom);
      }

      // What is under a point, for "Read Aloud from Here" and click-to-seek: whether it is
      // inside the live selection, its exact position, and the word there with its
      // surroundings as a fallback. `hit` is false for the blank space the caret snaps from.
      window.readerTTSOffsetAt = function (x, y) {
        const selection = window.getSelection();
        if (selection && selection.rangeCount && !selection.isCollapsed && selection.toString().trim()
            && covers(selection.getRangeAt(0), x, y)) return { inSelection: true };
        const caret = document.caretRangeFromPoint ? document.caretRangeFromPoint(x, y) : null;
        if (!caret) return null;
        const node = caret.startContainer;
        let offset = caret.startOffset;
        const value = node.nodeType === 3 ? node.nodeValue || "" : "";
        // The caret snaps to the nearer edge, so a click on the right half of a word's
        // last letter lands after the word. Step back onto the letter under the pointer.
        if (value && offset > 0) {
          const before = wholeCharacter(value, offset - 1);
          const letter = document.createRange();
          letter.setStart(node, before);
          letter.setEnd(node, offset);
          if (covers(letter, x, y)) offset = before;
        }
        offset = wholeCharacter(value, offset);
        const position = positionOf(node, offset);
        const host = parentOf(node);
        const section = host && host.closest ? host.closest(SECTIONS) : null;
        const sectionNumber = position ? position.sectionIndex : (section ? sectionIndex(section) : null);
        let hit = false;
        if (value && host && !host.closest(EXCLUDE)) {
          const whole = document.createRange();
          whole.selectNodeContents(node);
          hit = [...whole.getClientRects()].some(r => x >= r.left - 4 && x <= r.right + 4 && y >= r.top - 4 && y <= r.bottom + 4);
        }
        // Capped, because text without spaces (such as Chinese) would take the whole paragraph.
        let from = offset, to = offset;
        while (from > Math.max(0, offset - 24) && !/\s/.test(value[from - 1])) from -= 1;
        while (to < Math.min(value.length, offset + 24) && !/\s/.test(value[to])) to += 1;
        from = wholeCharacter(value, from);
        if (wholeCharacter(value, to) !== to) to += 1;
        return {
          inSelection: false, hit, position, sectionIndex: sectionNumber, text: value.slice(from, to),
          prefix: value.slice(wholeCharacter(value, Math.max(0, from - 40)), from),
          suffix: value.slice(to, wholeCharacter(value, Math.min(value.length, to + 40)))
        };
      };

      // Scrolls the user does themselves detach follow-text (see the spring for which ones).
      let lastPost = 0;
      function userScrolled() {
        if (!window.__readerTTSActive) return;
        const now = performance.now();
        if (now - lastPost < 250) return;
        lastPost = now;
        post({ kind: "tts-manual-scroll" });
      }
      window.addEventListener("resize", () => {
        stopSpring();
        window.__readerTTSProgrammaticUntil = Math.max(window.__readerTTSProgrammaticUntil, performance.now() + 300);
        scheduleRepaint();
      });
      // The rects are positioned once, so repaint when the text under them moves: a reflow,
      // a late image or font, or a scrolling table or code block.
      if (window.ResizeObserver) new ResizeObserver(scheduleRepaint).observe(document.body);
      if (document.fonts) document.fonts.addEventListener("loadingdone", scheduleRepaint);
      document.addEventListener("load", scheduleRepaint, true);
      document.addEventListener("scroll", event => {
        if (event.target !== document || spotlightEnabled) scheduleRepaint();
      }, { capture: true, passive: true });
    })();
    """#
}
