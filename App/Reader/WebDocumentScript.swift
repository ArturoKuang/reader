import Foundation
import ReaderCore

/// Page-side scroll tracking, anchor scrolling, live styling, code-copy buttons,
/// find-in-page, and click/context-menu reporting shared by EPUB and Markdown views.
enum WebDocumentScript {
    static func source(
        highlightsJSON: String,
        marginNotesJSON: String,
        showMarginNotes: Bool,
        theme: String,
        computedVisibility: Bool
    ) -> String {
        let annotationCSS = WebHTMLBuilder.javaScriptString(WebAnnotationScript.css)
        let themeLiteral = WebHTMLBuilder.javaScriptString(theme)
        return WebTTSScript.source + "\n" + WebAnnotationScript.source + "\n" + WebMermaidScript.source + "\n" + """
        window.__readerTTSComputedVisibility = \(computedVisibility);
        const sections = [...document.querySelectorAll("section[id^='spine-']")];
        if (sections.length) {
          const observer = new IntersectionObserver(entries => {
            const visible = entries.filter(entry => entry.isIntersecting).sort((a, b) => b.intersectionRatio - a.intersectionRatio)[0];
            if (!visible) return;
            const index = Number(visible.target.dataset.index || 0);
            if (window.webkit && window.webkit.messageHandlers.reader) window.webkit.messageHandlers.reader.postMessage({kind: "spine", index});
          }, { root: null, threshold: [0.2, 0.5] });
          sections.forEach(section => observer.observe(section));
        }
        let reportScroll = () => {
          const sections = [...document.querySelectorAll("section[id^='spine-']")];
          const y = window.scrollY || 0;
          let index = 0;
          let scrollY = 0;
          for (const section of sections) {
            const top = section.offsetTop;
            const height = section.offsetHeight || 1;
            if (y + 8 >= top && y < top + height) {
              index = Number(section.dataset.index || 0);
              scrollY = Math.min(1, Math.max(0, (y - top) / height));
              break;
            }
          }
          if (window.webkit && window.webkit.messageHandlers.reader) {
            window.webkit.messageHandlers.reader.postMessage({kind: "scroll", index, scrollY});
          }
        };
        let sectionTick = false;
        window.addEventListener("scroll", () => {
          if (sectionTick) return;
          sectionTick = true;
          requestAnimationFrame(() => {
            sectionTick = false;
            const all = [...document.querySelectorAll("section[data-tts-section]")];
            if (!all.length) return;
            const passed = all.filter(section => section.getBoundingClientRect().top <= window.innerHeight * 0.3);
            const current = passed.length ? passed[passed.length - 1] : all[0];
            window.webkit.messageHandlers.reader.postMessage({kind: "spine", index: Number(current.dataset.ttsSection)});
          });
        });
        window.readerScrollToAnchor = function(anchor) {
          const target = document.getElementById(anchor) || document.querySelector('section[data-anchor="' + CSS.escape(anchor) + '"]');
          if (!target) return;
          for (let el = target; el; el = el.parentElement) if (el.tagName === "DETAILS") el.open = true;
          target.scrollIntoView({behavior: "smooth", block: "start"});
        };
        window.readerStyle = function(theme, variables, columns, highlightCSS) {
          if (theme) { document.body.dataset.theme = theme; if (window.readerTTSSetTheme) window.readerTTSSetTheme(theme); }
          Object.entries(variables || {}).forEach(([key, value]) => document.body.style.setProperty(key, value));
          const article = document.getElementById("reader-md-article");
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
          const nextCSS = highlightCSS + " " + \(annotationCSS) + " .reader-flash { background: #ffe08a; transition: background 1s; } pre { position: relative; } .reader-copy { position: absolute; right: 8px; bottom: 8px; font: 11px -apple-system, sans-serif; opacity: 0; cursor: pointer; } pre:hover .reader-copy, .reader-copy:focus { opacity: 1; }";
          // Reassigning identical CSS would re-parse the sheet and restyle the whole page.
          if (style.textContent !== nextCSS) style.textContent = nextCSS;
          // Diagrams take their colors and type size from the variables just set.
          window.readerMermaidRender();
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
          const details = article.querySelectorAll("details");
          if (details.length === open.length) details.forEach((el, i) => { el.open = open[i]; });
          window.readerAddCopyButtons();
          window.readerMermaidRestore(diagrams);
          article.style.minHeight = "";
          window.readerMermaidRender();
          window.readerPaint(highlights);
          window.readerMarginNotes(notes, showMarginNotes);
          window.scrollTo(x, y);
        };
        let scrollRaf = 0;
        let dismissedBarInBurst = false;
        let barBurstTimer = 0;
        document.addEventListener("scroll", () => {
          // Follow-text scrolling must not take the bar away while it is being clicked.
          if (!dismissedBarInBurst && !(performance.now() < window.__readerTTSProgrammaticUntil)) {
            dismissedBarInBurst = true;
            if (window.webkit && window.webkit.messageHandlers.reader) window.webkit.messageHandlers.reader.postMessage({kind: "dismiss-bar"});
          }
          clearTimeout(barBurstTimer);
          barBurstTimer = setTimeout(() => { dismissedBarInBurst = false; }, 160);
          if (scrollRaf) return;
          scrollRaf = requestAnimationFrame(() => {
            scrollRaf = 0;
            reportScroll();
          });
        }, { capture: true, passive: true });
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
        window.readerTTSSetTheme(\(themeLiteral));
        const reportContextHighlight = event => {
          const painted = event.target && event.target.closest && event.target.closest("span[data-annotation-id]");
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
          const painted = event.target.closest && event.target.closest("span[data-annotation-id]");
          const selection = window.getSelection && window.getSelection();
          if (painted && painted.dataset.annotationId && (!selection || selection.isCollapsed) && window.webkit) {
            window.webkit.messageHandlers.reader.postMessage({kind: "open-highlight", id: painted.dataset.annotationId});
            return;
          }
        });
        """
    }
}
