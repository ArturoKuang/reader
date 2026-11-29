import Foundation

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
    /// Highlight colors for the four themes, SPEC.md Part 2 §3. They are indigo
    /// washes, so they stay apart from the six highlight swatches and the
    /// selection blue. `data-tts-theme` is set on `<html>` by `readerTTSSetTheme`.
    static let css = #"""
    #reader-tts-layer { position: absolute; left: 0; top: 0; width: 0; height: 0; margin: 0; padding: 0; pointer-events: none; -webkit-user-select: none; z-index: 2147483000; }
    #reader-tts-layer div { position: absolute; margin: 0; padding: 0; border-radius: 3px; pointer-events: none; background: var(--tts-sentence-bg, rgba(67, 83, 255, 0.08)); }
    #reader-tts-layer div.word { background: var(--tts-word-bg, rgba(67, 83, 255, 0.24)); }
    @media (prefers-color-scheme: dark) {
      :root[data-tts-theme="original"] { --tts-sentence-bg: rgba(129, 146, 255, 0.14); --tts-word-bg: rgba(129, 146, 255, 0.34); }
    }
    :root[data-tts-theme="paper"] { --tts-sentence-bg: rgba(58, 78, 176, 0.09); --tts-word-bg: rgba(58, 78, 176, 0.23); }
    :root[data-tts-theme="quiet"] { --tts-sentence-bg: rgba(58, 76, 210, 0.09); --tts-word-bg: rgba(58, 76, 210, 0.24); }
    :root[data-tts-theme="night"] { --tts-sentence-bg: rgba(136, 152, 255, 0.14); --tts-word-bg: rgba(136, 152, 255, 0.34); }
    """#

    /// The script text, with the highlight CSS embedded.
    static var source: String {
        let data = (try? JSONEncoder().encode(css)) ?? Data("\"\"".utf8)
        return body.replacingOccurrences(of: "style.textContent = TTS_CSS;", with: "style.textContent = " + String(decoding: data, as: UTF8.self) + ";")
    }

    private static let body = #"""
    (function () {
      if (window.readerTTSExtractSections) return;

      const EXCLUDE = '[data-tts-exclude="true"], .reader-glyph, .reader-note-pill, .reader-copy-btn, .reader-copy, script, style, noscript, template, title';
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

      // Block edges and <br> become one newline; the planner ends a sentence at each.
      function walk(root, items) {
        for (let child = root.firstChild; child; child = child.nextSibling) {
          if (child.nodeType === 3) { items.push({ node: child }); continue; }
          if (child.nodeType !== 1 || child.matches(EXCLUDE)) continue;
          const name = child.localName;
          if (name === "br") { items.push({ brk: true }); continue; }
          if (name === "math") {
            const spoken = child.hasAttribute("data-tts-spoken") ? child.getAttribute("data-tts-spoken") : (child.textContent || "").replace(/\s+/g, " ").trim();
            const display = child.getAttribute("display") === "block";
            if (display) items.push({ brk: true });
            items.push({ node: child, spoken });
            if (display) items.push({ brk: true });
            continue;
          }
          const block = BLOCKS.has(name);
          if (block) items.push({ brk: true });
          walk(child, items);
          if (block) items.push({ brk: true });
        }
      }

      function build(root) {
        const items = [];
        walk(root, items);
        let text = "";
        const table = [];
        for (const item of items) {
          if (item.brk) { if (text.length && !text.endsWith("\n")) text += "\n"; continue; }
          // Source line wraps are spaces, not sentence ends. Same length, so offsets stay 1:1.
          const value = item.spoken !== undefined ? item.spoken : (item.node.nodeValue || "").replace(/[\r\n]/g, " ");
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
        const box = range.getBoundingClientRect();
        if (box && (box.width || box.height)) return box;
        return range.getClientRects()[0] || null;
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

      // Mirrors TTSFollowPlanner in ReaderCore: "follow" scrolls once per line and only
      // outside the center deadzone, "recenter" always centers, "none" never scrolls.
      const DEADZONE = 0.12, SETTLE = 2;

      function reveal(a, intent, smooth) {
        if (!a || (intent !== "follow" && intent !== "recenter")) return false;
        const rect = anchorRect(a, intent);
        if (!rect) return false;
        const line = { section: a.section, mid: window.scrollY + rect.top + rect.height / 2, height: rect.height };
        if (intent === "follow" && handledLine && handledLine.section === line.section
            && Math.abs(handledLine.mid - line.mid) <= Math.max(handledLine.height, line.height) * 0.5) return true;
        handledLine = line;

        const doc = document.scrollingElement || document.documentElement;
        const height = window.innerHeight;
        const offX = doc.scrollWidth > window.innerWidth + 4 && (rect.left < 0 || rect.right > window.innerWidth);
        const left = offX ? Math.max(0, window.scrollX + rect.left - 24) : window.scrollX;
        // Two-page EPUB flows into columns one screen tall, so a visible line stays where it is.
        const columns = getComputedStyle(document.body).columnCount !== "auto";
        const visible = rect.top >= 0 && rect.bottom <= height - bottomInset;
        const fromCenter = line.mid - (window.scrollY + height * 0.5);
        const rest = columns ? visible : intent === "follow" && Math.abs(fromCenter) <= height * DEADZONE;
        const maxY = Math.max(0, doc.scrollHeight - height);
        const top = rest ? window.scrollY : Math.min(maxY, Math.max(0, line.mid - height * 0.5));
        if (Math.abs(top - window.scrollY) <= SETTLE && Math.abs(left - window.scrollX) <= SETTLE) return true;
        window.__readerTTSProgrammaticUntil = performance.now() + 600;
        window.scrollTo({ top, left, behavior: smooth ? "smooth" : "auto" });
        return true;
      }

      // One rect per run of text. A range's own rects would also include those of the
      // elements it spans, which doubles the tint.
      function textRects(range) {
        const root = range.commonAncestorContainer;
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
        const rects = [];
        let node = root;
        while (node) {
          let skip = false;
          if (node.nodeType === 1 && node !== root && node.matches(EXCLUDE)) skip = true;
          else if (node.nodeType === 1 && node.localName === "math") {
            if (range.intersectsNode(node)) rects.push(...node.getClientRects());
            skip = true;
          } else if (node.nodeType === 3 && range.intersectsNode(node)) {
            const part = document.createRange();
            part.setStart(node, node === range.startContainer ? range.startOffset : 0);
            part.setEnd(node, node === range.endContainer ? range.endOffset : node.nodeValue.length);
            if (!part.collapsed) rects.push(...part.getClientRects());
          }
          if (skip) {
            // Past this subtree: the next sibling of it or of an ancestor.
            while (walker.currentNode !== root && !walker.nextSibling()) walker.parentNode();
            node = walker.currentNode === root ? null : walker.currentNode;
          } else node = walker.nextNode();
        }
        return rects.filter(rect => rect.width > 0 && rect.height > 0);
      }

      // Replaces every painted rect, so nothing from an earlier position can remain.
      function paint(a) {
        let layer = document.getElementById("reader-tts-layer");
        if (!layer) {
          if (!a) return;
          layer = document.createElement("div");
          layer.id = "reader-tts-layer";
          layer.dataset.ttsExclude = "true";
          layer.setAttribute("aria-hidden", "true");
          document.body.appendChild(layer);
        }
        layer.textContent = "";
        if (!a) return;
        // Measured from the layer itself, whatever the page makes its containing block.
        const origin = layer.getBoundingClientRect();
        for (const [range, className] of [[a.sentRange, "sentence"], [a.wordRange, "word"]]) {
          if (!range) continue;
          for (const rect of textRects(range)) {
            const box = document.createElement("div");
            box.className = className;
            box.style.cssText = "left:" + (rect.left - origin.left) + "px;top:" + (rect.top - origin.top) + "px;width:" + rect.width + "px;height:" + rect.height + "px";
            layer.appendChild(box);
          }
        }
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

      window.readerTTSClear = function () {
        last = null;
        active = null;
        handledLine = null;
        paint(null);
      };

      // Painting or replacing the article rewrites text nodes. Drop the table and repaint.
      window.readerTTSInvalidate = function () {
        cache.clear();
        if (last) apply(last, "none");
      };

      window.readerTTSReset = function () {
        window.readerTTSClear();
        cache.clear();
      };

      window.readerTTSScrollToActive = function (animated) {
        if (!active) return false;
        return reveal(active, "recenter", animated === true);
      };

      window.readerTTSSetBottomInset = function (px) {
        window.__readerTTSActive = px > 0;
        bottomInset = Math.max(0, px);
        document.body.style.paddingBottom = px > 0 ? (px + 40) + "px" : "";
        scheduleRepaint();
      };

      // The first text on screen, as a section index and an offset into that section's text.
      window.readerTTSViewportStart = function () {
        const probe = 8;
        const bottomOf = (node, atomic, from) => {
          const range = document.createRange();
          if (atomic) range.selectNode(node); else { range.setStart(node, from); range.setEnd(node, Math.min(from + 1, node.nodeValue.length)); }
          const rects = range.getClientRects();
          return rects.length ? rects[0].bottom : null;
        };
        for (const el of sections()) {
          if (el.getBoundingClientRect().bottom <= probe) continue;
          const index = sectionIndex(el);
          const data = dataFor(index);
          if (!data) continue;
          for (const entry of data.table) {
            const value = entry.atomic ? "x" : (entry.node.nodeValue || "");
            if (!value.trim()) continue;
            const range = document.createRange();
            if (entry.atomic) range.selectNode(entry.node); else range.selectNodeContents(entry.node);
            const box = range.getBoundingClientRect();
            if (!(box.bottom > probe)) continue;
            if (entry.atomic) return { sectionIndex: index, offset: entry.start };
            // Inside a node that wraps, find the first character below the top edge.
            let lo = 0, hi = value.length;
            while (lo < hi) {
              const mid = (lo + hi) >> 1;
              const bottom = bottomOf(entry.node, false, mid);
              if (bottom === null || bottom > probe) hi = mid; else lo = mid + 1;
            }
            return { sectionIndex: index, offset: entry.start + Math.min(lo, value.length - 1) };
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

      // What is under a point, for "Read Aloud from Here": whether it is inside the live
      // selection, its exact position, and the word there with its surroundings as a fallback.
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
          const letter = document.createRange();
          letter.setStart(node, offset - 1);
          letter.setEnd(node, offset);
          if (covers(letter, x, y)) offset -= 1;
        }
        const position = positionOf(node, offset);
        const host = node.nodeType === 1 ? node : node.parentElement;
        const section = host && host.closest ? host.closest(SECTIONS) : null;
        const sectionNumber = position ? position.sectionIndex : (section ? sectionIndex(section) : null);
        let from = offset, to = offset;
        while (from > 0 && !/\s/.test(value[from - 1])) from -= 1;
        while (to < value.length && !/\s/.test(value[to])) to += 1;
        return {
          inSelection: false, position, sectionIndex: sectionNumber,
          text: value.slice(from, to), prefix: value.slice(Math.max(0, from - 40), from), suffix: value.slice(to, to + 40)
        };
      };

      // Scrolls the user does themselves detach follow-text. The bridge's own smooth
      // scroll sets a window; scroll events inside it keep extending it until it settles.
      let lastPost = 0;
      function userScrolled() {
        if (!window.__readerTTSActive) return;
        const now = performance.now();
        if (now - lastPost < 250) return;
        lastPost = now;
        post({ kind: "tts-manual-scroll" });
      }
      window.addEventListener("wheel", userScrolled, { passive: true });
      window.addEventListener("touchmove", userScrolled, { passive: true });
      window.addEventListener("scroll", () => {
        const now = performance.now();
        if (now <= window.__readerTTSProgrammaticUntil) {
          window.__readerTTSProgrammaticUntil = Math.max(window.__readerTTSProgrammaticUntil, now + 120);
          return;
        }
        userScrolled();
      }, { passive: true });
      window.addEventListener("resize", () => {
        window.__readerTTSProgrammaticUntil = Math.max(window.__readerTTSProgrammaticUntil, performance.now() + 300);
        scheduleRepaint();
      });
      // The rects are positioned once, so repaint when the text under them moves: a reflow,
      // a late image or font, or a scrolling table or code block.
      if (window.ResizeObserver) new ResizeObserver(scheduleRepaint).observe(document.body);
      if (document.fonts) document.fonts.addEventListener("loadingdone", scheduleRepaint);
      document.addEventListener("load", scheduleRepaint, true);
      document.addEventListener("scroll", event => { if (event.target !== document) scheduleRepaint(); }, { capture: true, passive: true });
    })();
    """#
}
