import Foundation
import ReaderCore

/// Page-side scroll tracking, anchor scrolling, live styling, code-copy buttons,
/// find-in-page, and click/context-menu reporting shared by EPUB and Markdown views.
enum WebDocumentScript {
    static func source(
        highlightsJSON: String,
        marginNotesJSON: String,
        showMarginNotes: Bool,
        echoesJSON: String,
        theme: String,
        computedVisibility: Bool
    ) -> String {
        let annotationCSS = WebHTMLBuilder.javaScriptString(WebAnnotationScript.css + "\n" + WebReadingSurface.style + "\n" + WebHelpScript.css)
        let themeLiteral = WebHTMLBuilder.javaScriptString(theme)
        return WebReadingSurface.script + "\n" + WebTTSScript.source + "\n" + WebAnnotationScript.source + "\n" + WebMermaidScript.source + "\n" + WebHelpScript.source + "\n" + """
        window.__readerTTSComputedVisibility = \(computedVisibility);
        const allSections = () => [...document.querySelectorAll("section[id^='spine-'], section[data-tts-section]")];
        const sectionIndexOf = el => Number(el.dataset.index ?? el.dataset.ttsSection ?? 0);
        let cachedSections = null;
        let lastReportedSpine = -1;
        const invalidateSectionMetrics = () => { cachedSections = null; };
        window.__readerInvalidateSectionMetrics = invalidateSectionMetrics;
        const sectionMetrics = () => {
          if (cachedSections) return cachedSections;
          cachedSections = allSections().map(el => ({
            element: el, index: sectionIndexOf(el),
            top: el.offsetTop,
            height: Math.max(el.offsetHeight || 0, 1)
          }));
          return cachedSections;
        };
        window.addEventListener("resize", invalidateSectionMetrics, { passive: true });
        if (typeof ResizeObserver !== "undefined" && document.body) {
          new ResizeObserver(invalidateSectionMetrics).observe(document.body);
        }
        document.addEventListener("toggle", invalidateSectionMetrics, true);

        const sections = [...document.querySelectorAll("section[id^='spine-']")];
        if (sections.length) {
          const observer = new IntersectionObserver(entries => {
            const visible = entries.filter(entry => entry.isIntersecting).sort((a, b) => b.intersectionRatio - a.intersectionRatio)[0];
            if (!visible) return;
            const index = Number(visible.target.dataset.index || 0);
            if (index === lastReportedSpine) return;
            lastReportedSpine = index;
            if (window.webkit && window.webkit.messageHandlers.reader) window.webkit.messageHandlers.reader.postMessage({kind: "spine", index});
          }, { root: null, threshold: [0.2, 0.5] });
          sections.forEach(section => observer.observe(section));
        }

        const sectionStateAtScroll = y => {
          const items = sectionMetrics();
          if (!items.length) {
            const maxScroll = Math.max(document.documentElement.scrollHeight - window.innerHeight, 1);
            return { index: 0, scrollY: Math.min(1, Math.max(0, y / maxScroll)) };
          }
          const probe = y + 8;
          let lo = 0, hi = items.length - 1, best = 0;
          while (lo <= hi) {
            const mid = (lo + hi) >> 1;
            if (items[mid].top <= probe) { best = mid; lo = mid + 1; }
            else { hi = mid - 1; }
          }
          const current = items[best];
          const [logicalY, gap] = window.readerNoteOffset?.(y, current.element) || [y, 0];
          const scrollY = Math.min(1, Math.max(0, (logicalY - current.top) / Math.max(1, current.height - gap)));
          return { index: current.index, scrollY };
        };
        window.readerCurrentScrollState = function() {
          const state = sectionStateAtScroll(window.scrollY || 0);
          lastReportedSpine = state.index;
          return state;
        };

        let restoring = 0;
        // A line found since then is a better place than the one being restored.
        window.readerStopRestoring = () => cancelAnimationFrame(restoring);
        window.readerRestoreScroll = function(index, fraction) {
          const frac = (typeof fraction === "number" && Number.isFinite(fraction)) ? Math.min(1, Math.max(0, fraction)) : 0;
          const apply = () => {
            const el = document.querySelector('section[data-index="' + index + '"], section[data-tts-section="' + index + '"]');
            if (el) {
              const top = (index === 0 && frac <= 0.0005 && document.querySelector("#reader-md-article, #reader-html-article"))
                ? 0
                : Math.max(0, el.offsetTop + (el.offsetHeight || 0) * frac);
              window.scrollTo({ top, left: 0, behavior: "auto" });
              return true;
            }
            const total = Math.max(document.documentElement.scrollHeight, document.body.scrollHeight, 1);
            window.scrollTo({ top: Math.max(0, total * frac), left: 0, behavior: "auto" });
            return false;
          };
          const ok = apply();
          restoring = requestAnimationFrame(apply);
          return ok;
        };
        window.readerScrollToAnchor = function(anchor) {
          const target = document.getElementById(anchor) || document.querySelector('section[data-anchor="' + CSS.escape(anchor) + '"]');
          if (!target) return null;
          let openedDetails = false;
          for (let el = target; el; el = el.parentElement) {
            if (el.tagName === "DETAILS" && !el.open) { el.open = true; openedDetails = true; }
          }
          if (openedDetails) invalidateSectionMetrics();
          target.scrollIntoView({behavior: "auto", block: "start"});
          return window.readerCurrentScrollState();
        };
        window.readerStyle = function(theme, variables, columns, highlightCSS) {
          if (theme) { document.body.dataset.theme = theme; if (window.readerTTSSetTheme) window.readerTTSSetTheme(theme); }
          Object.entries(variables || {}).forEach(([key, value]) => document.body.style.setProperty(key, value));
          const article = document.querySelector("#reader-md-article, #reader-html-article");
          if (article) {
            article.style.columnCount = columns ? "2" : "auto";
            document.body.style.maxWidth = columns ? "1400px" : "720px";
          }
          let style = document.getElementById("reader-app-style");
          if (!style) {
            style = document.createElement("style");
            style.id = "reader-app-style";
            document.head.appendChild(style);
          }
          const nextCSS = highlightCSS + " " + \(annotationCSS) + " .reader-flash { background: rgba(70,153,129,.28); transition: background .3s; } pre { position: relative; } .reader-copy { position: absolute; right: 8px; bottom: 8px; font: 11px -apple-system, sans-serif; opacity: 0; cursor: pointer; } pre:hover .reader-copy, .reader-copy:focus { opacity: 1; }";
          // Reassigning identical CSS would re-parse the sheet and restyle the whole page.
          if (style.textContent !== nextCSS) style.textContent = nextCSS;
          // Diagrams take their colors and type size from the variables just set.
          window.readerMermaidRender();
          invalidateSectionMetrics();
          if (window.readerLayoutMarginNotes) window.readerLayoutMarginNotes();
        };
        window.readerAddCopyButtons = function() {
          document.querySelectorAll("#reader-md-article pre").forEach(pre => {
            const button = document.createElement("button");
            button.className = "reader-copy";
            button.dataset.ttsExclude = "true";
            button.textContent = "Copy";
            button.addEventListener("click", () => window.webkit.messageHandlers.reader.postMessage({kind: "copy", code: pre.querySelector("code").textContent}));
            pre.appendChild(button);
          });
        };
        window.readerAddCopyButtons();
        window.readerReplaceArticle = function(html, highlights, notes, showMarginNotes) {
          const x = window.scrollX, y = window.scrollY;
          if (window.readerTTSReset) window.readerTTSReset();
          const article = document.getElementById("reader-md-article");
          const open = [...article.querySelectorAll("details")].map(el => el.open);
          const diagrams = window.readerMermaidCapture();
          article.style.minHeight = article.offsetHeight + "px";
          article.innerHTML = html;
          window.readerChapterOpenings?.();
          const details = article.querySelectorAll("details");
          if (details.length === open.length) details.forEach((el, i) => { el.open = open[i]; });
          window.readerAddCopyButtons();
          window.readerMermaidRestore(diagrams);
          article.style.minHeight = "";
          window.readerMermaidRender();
          window.readerPaint(highlights);
          window.readerMarginNotes(notes, showMarginNotes);
          invalidateSectionMetrics();
          window.scrollTo(x, y);
        };
        let scrollRaf = 0;
        let scrollIdleTimer = 0;
        let lastScrollPostAt = 0;
        const SCROLL_POST_INTERVAL_MS = 140;
        const emitScrollState = force => {
          const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.reader;
          if (!handler) return;
          const state = sectionStateAtScroll(window.scrollY || 0);
          const sectionChanged = state.index !== lastReportedSpine;
          if (sectionChanged) lastReportedSpine = state.index;
          const now = performance.now();
          if (force || sectionChanged || (now - lastScrollPostAt) >= SCROLL_POST_INTERVAL_MS) {
            lastScrollPostAt = now;
            handler.postMessage({kind: "scroll", index: state.index, scrollY: state.scrollY});
          }
        };
        // Tells the shelf what the reader last saw. Text is enough: no markup and no more than a screen of it.
        window.readerReportLine = function() {
          const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.reader;
          if (!handler) return;
          const blocks = "p, li, blockquote, dd, dt, td, pre, figcaption, h1, h2, h3, h4, h5, h6";
          for (let y = 56; y < Math.min(innerHeight, 420); y += 18) {
            const caret = document.caretRangeFromPoint(innerWidth * 0.36, y) || document.caretRangeFromPoint(innerWidth * 0.5, y);
            const node = caret && (caret.startContainer.nodeType === 1 ? caret.startContainer : caret.startContainer.parentElement);
            const block = node && node.closest(blocks);
            if (!block || block.getBoundingClientRect().bottom < 48) continue;
            const before = document.createRange();
            before.setStart(block, 0);
            before.setEnd(caret.startContainer, caret.startOffset);
            let text = block.textContent;
            const at = before.toString().length;
            // Read on past the end of a section: a heading is often alone in its own.
            const walk = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT);
            walk.currentNode = block;
            for (let last = block, steps = 0; text.length < at + 900 && steps < 400 && walk.nextNode(); steps += 1) {
              if (last.contains(walk.currentNode) || !walk.currentNode.matches(blocks)) continue;
              last = walk.currentNode;
              text += "\\n" + last.textContent;
            }
            handler.postMessage({kind: "line", text: text.slice(0, at + 1500), at});
            return;
          }
        };
        window.addEventListener("scroll", () => {
          if (!scrollRaf) {
            scrollRaf = requestAnimationFrame(() => {
              scrollRaf = 0;
              emitScrollState(false);
            });
          }
          if (scrollIdleTimer) clearTimeout(scrollIdleTimer);
          scrollIdleTimer = setTimeout(() => {
            scrollIdleTimer = 0;
            emitScrollState(true);
            window.readerReportLine();
          }, SCROLL_POST_INTERVAL_MS);
        }, { passive: true });
        document.addEventListener("mouseup", () => {
          const value = window.readerSelection();
          if (window.webkit && window.webkit.messageHandlers.reader) window.webkit.messageHandlers.reader.postMessage(value || {kind: "selection-cleared"});
        });
        window.readerFind = function(query, forward, fresh) {
          if (!query) return false;
          const needle = query.toLowerCase();
          // A drawn diagram's source block is hidden; a match there could not be shown.
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
            acceptNode: node => node.parentElement && node.parentElement.closest("[hidden]") ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
          });
          const hits = [];
          while (walker.nextNode()) {
            const node = walker.currentNode;
            const hay = (node.nodeValue || "").toLowerCase();
            let from = 0;
            while (from < hay.length) {
              const at = hay.indexOf(needle, from);
              if (at < 0) break;
              hits.push({node: node, at: at, end: at + needle.length});
              from = at + needle.length;
            }
          }
          if (!hits.length) return false;
          const selection = window.getSelection();
          const atStart = window.scrollY <= 8 && (!selection || !selection.rangeCount || selection.isCollapsed);
          let index = forward ? 0 : hits.length - 1;
          if (!(fresh && atStart) && selection && selection.rangeCount && selection.focusNode) {
            const cursorNode = selection.focusNode;
            const backEdge = Math.min(selection.anchorOffset || 0, selection.focusOffset || 0);
            const forwardEdge = Math.max(selection.anchorOffset || 0, selection.focusOffset || 0);
            const cursorOffset = fresh ? backEdge : (forward ? forwardEdge : backEdge);
            const step = forward ? 1 : -1;
            let found = -1;
            for (let i = forward ? 0 : hits.length - 1; i >= 0 && i < hits.length; i += step) {
              const hit = hits[i];
              let take = false;
              if (hit.node === cursorNode) {
                take = forward ? hit.at >= cursorOffset : hit.end <= cursorOffset;
              } else if (cursorNode.compareDocumentPosition) {
                const position = cursorNode.compareDocumentPosition(hit.node);
                take = forward
                  ? (position & Node.DOCUMENT_POSITION_FOLLOWING) !== 0
                  : (position & Node.DOCUMENT_POSITION_PRECEDING) !== 0;
              }
              if (take) { found = i; break; }
            }
            if (found >= 0) index = found;
          }
          const hit = hits[index];
          const range = document.createRange();
          range.setStart(hit.node, hit.at);
          range.setEnd(hit.node, Math.min(hit.end, (hit.node.nodeValue || "").length));
          const sel = window.getSelection();
          sel.removeAllRanges();
          sel.addRange(range);
          const holder = hit.node.parentElement;
          if (holder && holder.scrollIntoView) holder.scrollIntoView({block: "center"});
          return true;
        };
        window.readerPaint(\(highlightsJSON));
        window.readerMarginNotes(\(marginNotesJSON), \(showMarginNotes ? "true" : "false"));
        window.readerEchoes(\(echoesJSON));
        window.readerTTSSetTheme(\(themeLiteral));
        const reportContextHighlight = event => {
          const painted = event.target && event.target.closest && event.target.closest("span[data-annotation-id]:not(.reader-hl-word)");
          if (window.webkit) window.webkit.messageHandlers.reader.postMessage({kind: "context-highlight", id: painted ? painted.dataset.annotationId : null});
        };
        document.addEventListener("mousedown", event => {
          if (event.button === 2 || event.ctrlKey) reportContextHighlight(event);
        }, true);
        document.addEventListener("contextmenu", reportContextHighlight, true);
        document.addEventListener("click", event => {
          const glyph = event.target.closest && event.target.closest(".reader-glyph, .reader-margin-note");
          if (glyph && glyph.dataset.id && window.webkit) {
            window.webkit.messageHandlers.reader.postMessage({kind: "note", id: glyph.dataset.id, option: !!event.altKey});
            return;
          }
          // A click on a highlight opens its note; a drag that ends on one is a selection.
          // A note on a whole passage opens from its dot, so its words stay plain text.
          const painted = event.target.closest && event.target.closest("span[data-annotation-id]:not(.reader-hl-dot)");
          const selection = window.getSelection && window.getSelection();
          if (painted && painted.matches(".reader-hl-word") && (!selection || selection.isCollapsed) && window.webkit) {
            if (!event.target.closest("a[href]")) window.webkit.messageHandlers.reader.postMessage(window.readerTrace(painted.dataset.annotationId, painted));
            return;
          }
          if (painted && painted.dataset.annotationId && (!selection || selection.isCollapsed) && window.webkit) {
            window.webkit.messageHandlers.reader.postMessage({kind: "open-highlight", id: painted.dataset.annotationId, option: !!event.altKey});
            return;
          }
          if (event.button !== 0 || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
          if (selection && !selection.isCollapsed) return;
          const target = event.target && event.target.nodeType === 1 ? event.target : event.target && event.target.parentElement;
          if (!target || !window.webkit || !window.webkit.messageHandlers.reader) return;
          if (target.closest("a[href], button, summary, input, textarea, select")) return;
          const postImage = payload => window.webkit.messageHandlers.reader.postMessage(Object.assign({kind: "open-image"}, payload));
          const img = target.closest("img");
          if (img && img.complete && img.naturalWidth > 0 && img.naturalHeight > 0) {
            const rect = img.getBoundingClientRect();
            if (Math.max(rect.width, rect.height) >= 24) {
              const figCaption = img.closest("figure") && img.closest("figure").querySelector("figcaption");
              const alt = (img.alt || img.title || (figCaption ? figCaption.textContent : "") || "").trim();
              postImage({src: img.currentSrc || img.src, alt, width: img.naturalWidth, height: img.naturalHeight});
              event.preventDefault();
              return;
            }
          }
          const mermaidHost = target.closest("figure.md-mermaid[data-mermaid='rendered'] > .md-mermaid-diagram");
          if (mermaidHost && mermaidHost.shadowRoot) {
            const svg = mermaidHost.shadowRoot.querySelector("svg");
            if (svg) {
              const box = svg.viewBox && svg.viewBox.baseVal;
              const rect = svg.getBoundingClientRect();
              const width = (box && box.width > 0) ? box.width : rect.width;
              const height = (box && box.height > 0) ? box.height : rect.height;
              const bodyStyle = getComputedStyle(document.body);
              const bg = bodyStyle.getPropertyValue("--bg").trim() || bodyStyle.backgroundColor || "";
              postImage({svg: new XMLSerializer().serializeToString(svg), alt: "Diagram", width, height, background: bg});
              event.preventDefault();
              return;
            }
          }
          const inlineSVG = target.closest("svg");
          if (inlineSVG) {
            const rect = inlineSVG.getBoundingClientRect();
            if (rect.width >= 48 && rect.height >= 48) {
              const wrappedImages = inlineSVG.querySelectorAll("image");
              const shapes = inlineSVG.querySelectorAll("path, rect, circle, ellipse, polygon, polyline, line, text");
              if (wrappedImages.length === 1 && shapes.length === 0) {
                const href = wrappedImages[0].getAttribute("href") || wrappedImages[0].getAttribute("xlink:href") || wrappedImages[0].getAttributeNS("http://www.w3.org/1999/xlink", "href");
                if (href) {
                  postImage({src: href, alt: (inlineSVG.getAttribute("aria-label") || "").trim(), width: rect.width, height: rect.height});
                  event.preventDefault();
                  return;
                }
              }
              const box = inlineSVG.viewBox && inlineSVG.viewBox.baseVal;
              const width = (box && box.width > 0) ? box.width : rect.width;
              const height = (box && box.height > 0) ? box.height : rect.height;
              postImage({svg: new XMLSerializer().serializeToString(inlineSVG), alt: (inlineSVG.getAttribute("aria-label") || "").trim(), width, height});
              event.preventDefault();
              return;
            }
          }
        });
        """
    }
}
