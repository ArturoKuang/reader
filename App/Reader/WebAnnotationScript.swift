import Foundation
import ReaderCore

/// The page-side half of selections, highlights, margin notes, and quote flashes
/// for EPUB and Markdown. A quote is matched against the text of the whole page, so
/// it may span formatting elements, several text nodes, or several blocks.
enum WebAnnotationScript {
    static let source = #"""
    (function () {
      // Text Reader injects into the article; never part of a quote.
      const SKIP = "script, style, noscript, template, .reader-glyph, .reader-note-pill, .reader-margin-note, #reader-margin-layer, .reader-copy, [data-tts-exclude=\"true\"]";
      const BLOCKS = new Set(["address", "article", "aside", "blockquote", "body", "caption", "dd", "details", "div", "dl", "dt", "figcaption", "figure", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul"]);
      // A span around the formatting whitespace inside these would be a stray child.
      const CONTAINERS = "article, blockquote, body, details, div, dl, ol, section, table, tbody, tfoot, thead, tr, ul";

      // The page text with every whitespace run, block edge, and <br> as one space.
      // `runs` maps positions in it back to the text nodes.
      function pageIndex(root) {
        let text = "", gap = false;
        const nodes = [], runs = [];
        (function walk(container) {
          for (let child = container.firstChild; child; child = child.nextSibling) {
            if (child.nodeType === 3) {
              const node = nodes.push(child) - 1;
              const words = /\S+/g;
              let end = 0, word;
              while ((word = words.exec(child.nodeValue))) {
                if (text && (gap || word.index > end)) text += " ";
                gap = false;
                runs.push({ at: text.length, node, offset: word.index });
                text += word[0];
                end = words.lastIndex;
              }
              if (end < child.nodeValue.length) gap = true;
            } else if (child.nodeType === 1 && !child.matches(SKIP)) {
              const block = BLOCKS.has(child.localName);
              if (block || child.localName === "br") gap = true;
              walk(child);
              if (block) gap = true;
            }
          }
        })(root || document.body);
        return { text, nodes, runs };
      }

      function normalize(quote) { return String(quote || "").replace(/\s+/g, " ").trim(); }

      function pointAt(index, position) {
        let lo = 0, hi = index.runs.length - 1;
        while (lo < hi) {
          const mid = (lo + hi + 1) >> 1;
          if (index.runs[mid].at <= position) lo = mid; else hi = mid - 1;
        }
        const run = index.runs[lo];
        return { node: run.node, offset: run.offset + position - run.at };
      }

      // Each occurrence of `quote` in document order: where it starts in the page text, and the
      // text node slices it covers.
      function* occurrenceRuns(index, quote) {
        const needle = normalize(quote);
        if (!needle) return;
        for (let at = index.text.indexOf(needle); at >= 0; at = index.text.indexOf(needle, at + 1)) {
          const first = pointAt(index, at), last = pointAt(index, at + needle.length - 1);
          const slices = [];
          for (let node = first.node; node <= last.node; node++) {
            const from = node === first.node ? first.offset : 0;
            const to = node === last.node ? last.offset + 1 : index.nodes[node].nodeValue.length;
            if (to > from) slices.push({ node, from, to });
          }
          yield { at, end: at + needle.length, slices };
        }
      }

      function* occurrences(index, quote) {
        for (const run of occurrenceRuns(index, quote)) yield run.slices;
      }

      function commonSuffix(a, b) {
        let n = 0;
        while (n < a.length && n < b.length && a[a.length - 1 - n] === b[b.length - 1 - n]) n++;
        return n;
      }

      function commonPrefix(a, b) {
        let n = 0;
        while (n < a.length && n < b.length && a[n] === b[n]) n++;
        return n;
      }

      // Repeated quotes are told apart by the text around them: the more of the stored prefix and
      // suffix an occurrence shares, the likelier it is the one that was selected. Equal scores
      // (including no context at all) keep document order.
      // An EPUB highlight belongs to one spine item, or else one chapter. The same words in
      // another chapter stay unpainted. Markdown sections carry no spine index.
      function inScope(index, mark, run) {
        const hasSpine = mark.spine !== undefined && mark.spine !== null;
        const hasChapter = mark.chapter !== undefined && mark.chapter !== null;
        if (!hasSpine && !hasChapter) return true;
        const first = run.slices[0];
        const node = first && index.nodes[first.node];
        const section = node && node.parentElement && node.parentElement.closest("section[data-index]");
        if (!section) return true;
        if (hasSpine) return section.dataset.index !== "" && Number(section.dataset.index) === mark.spine;
        return section.dataset.chapter !== "" && Number(section.dataset.chapter) === mark.chapter;
      }

      function rankedOccurrences(index, mark) {
        const prefix = normalize(mark.prefix), suffix = normalize(mark.suffix);
        const runs = [...occurrenceRuns(index, mark.quote)].filter(run => inScope(index, mark, run));
        if (runs.length < 2 || (!prefix && !suffix)) return runs;
        const score = run => {
          const before = index.text.slice(Math.max(0, run.at - prefix.length - 1), run.at).trimEnd();
          const after = index.text.slice(run.end, run.end + suffix.length + 1).trimStart();
          return commonSuffix(before, prefix) + commonPrefix(after, suffix);
        };
        return runs.map((run, order) => ({ run, order, score: score(run) }))
          .sort((a, b) => b.score - a.score || a.order - b.order)
          .map(entry => entry.run);
      }

      function wrappable(node, from, to) {
        const parent = node.parentElement;
        if (!parent || parent.closest("math, [class*='reader-hl']")) return false;
        return !!node.nodeValue.slice(from, to).trim() || !parent.matches(CONTAINERS);
      }

      // `pieces` do not overlap. Working from the end keeps earlier offsets valid.
      function wrap(node, pieces) {
        const spans = [];
        pieces.sort((a, b) => b.from - a.from).forEach(piece => {
          if (piece.to < node.nodeValue.length) node.splitText(piece.to);
          const target = piece.from > 0 ? node.splitText(piece.from) : node;
          const span = document.createElement("span");
          span.className = piece.className;
          if (piece.id) span.dataset.annotationId = piece.id;
          target.parentNode.insertBefore(span, target);
          span.appendChild(target);
          spans.unshift(span);
        });
        return spans;
      }

      function unwrap(span) {
        const parent = span.parentNode;
        if (!parent) return;
        while (span.firstChild) parent.insertBefore(span.firstChild, span);
        parent.removeChild(span);
        parent.normalize();
      }

      // Moving selected text into a highlight span collapses WebKit's live range.
      // Preserve its exact endpoints so Add Note still sees the same passage after repaint.
      function rememberSelection() {
        const selection = document.getSelection();
        if (!selection || selection.isCollapsed || !selection.rangeCount) return null;
        const text = selection.toString();
        function endpoint(node, offset) {
          if (node.nodeType !== Node.TEXT_NODE) return null;
          let parent = node.parentElement;
          while (parent && parent.matches("span[data-annotation-id]")) parent = parent.parentElement;
          if (!parent) return null;
          const before = document.createRange();
          before.selectNodeContents(parent);
          before.setEnd(node, offset);
          return { parent, offset: before.toString().length };
        }
        const anchor = endpoint(selection.anchorNode, selection.anchorOffset);
        const focus = endpoint(selection.focusNode, selection.focusOffset);
        if (!anchor || !focus) return null;
        return function restore() {
          if (selection.toString() === text) return;
          function resolve({ parent, offset }) {
            if (!parent.isConnected) return null;
            const walker = document.createTreeWalker(parent, NodeFilter.SHOW_TEXT);
            while (walker.nextNode()) {
              const node = walker.currentNode;
              if (offset <= node.length) return [node, offset];
              offset -= node.length;
            }
            return null;
          }
          const a = resolve(anchor), b = resolve(focus);
          if (a && b) selection.setBaseAndExtent(...a, ...b);
        };
      }

      window.readerPaint = function (marks) {
        const restore = rememberSelection();
        document.querySelectorAll("span[class^='reader-hl-']").forEach(unwrap);
        const index = pageIndex();
        const claimed = new Map(); // node position -> pieces already taken
        (marks || []).forEach(mark => {
          // The first occurrence that still has unpainted text gets this mark.
          for (const { slices } of rankedOccurrences(index, mark)) {
            const fresh = [];
            slices.forEach(slice => {
              let free = [[slice.from, slice.to]];
              (claimed.get(slice.node) || []).forEach(taken => {
                free = free.flatMap(([from, to]) => [[from, Math.min(to, taken.from)], [Math.max(from, taken.to), to]].filter(([a, b]) => b > a));
              });
              free.forEach(([from, to]) => {
                if (wrappable(index.nodes[slice.node], from, to)) fresh.push({ node: slice.node, from, to, id: mark.id, className: "reader-hl-" + (mark.color || 1) });
              });
            });
            if (!fresh.some(piece => index.nodes[piece.node].nodeValue.slice(piece.from, piece.to).trim())) continue;
            fresh.forEach(piece => {
              if (!claimed.has(piece.node)) claimed.set(piece.node, []);
              claimed.get(piece.node).push(piece);
            });
            break;
          }
        });
        claimed.forEach((pieces, node) => wrap(index.nodes[node], pieces));
        if (restore) restore();
        if (window.readerTTSInvalidate) window.readerTTSInvalidate();
      };

      const NOTE_ICON = '<svg viewBox="0 0 12 12" aria-hidden="true"><path d="M1.5 8.2 8.7 1l2.3 2.3-7.2 7.2L1 11Z"/></svg>';

      let lastMarginNotes = [];
      let showMarginCards = false;
      let marginLayoutRaf = 0;
      let marginResizeObserver = null;
      let marginResizeInstalled = false;

      function scheduleMarginLayout() {
        if (!showMarginCards || marginLayoutRaf) return;
        marginLayoutRaf = requestAnimationFrame(() => {
          marginLayoutRaf = 0;
          layoutMarginCards();
        });
      }

      function detachMarginObservers() {
        if (marginLayoutRaf) { cancelAnimationFrame(marginLayoutRaf); marginLayoutRaf = 0; }
        if (marginResizeObserver) { marginResizeObserver.disconnect(); marginResizeObserver = null; }
        if (marginResizeInstalled) {
          window.removeEventListener("resize", scheduleMarginLayout);
          marginResizeInstalled = false;
        }
      }

      function ensureMarginObservers() {
        if (!marginResizeObserver && typeof ResizeObserver !== "undefined" && document.body) {
          marginResizeObserver = new ResizeObserver(scheduleMarginLayout);
          marginResizeObserver.observe(document.body);
        }
        if (!marginResizeInstalled) {
          window.addEventListener("resize", scheduleMarginLayout);
          marginResizeInstalled = true;
        }
      }

      function clearMarginLayer() {
        const existing = document.getElementById("reader-margin-layer");
        if (existing) existing.remove();
        const root = document.documentElement;
        root.classList.remove("reader-margin-notes-on", "reader-margin-notes-shift");
        root.style.removeProperty("--reader-mn-left");
        root.style.removeProperty("--reader-mn-right");
        root.style.removeProperty("--reader-mn-maxw");
        root.style.removeProperty("--reader-mn-pad-l");
        root.style.removeProperty("--reader-mn-pad-r");
        root.style.removeProperty("--reader-mn-fg");
      }

      function anchorRectForNote(id) {
        const key = CSS.escape(id);
        const spans = [...document.querySelectorAll("span[data-annotation-id=\"" + key + "\"]")];
        for (const el of spans) {
          const rect = el.getBoundingClientRect();
          if (rect.width > 0 && rect.height > 0) return rect;
        }
        const glyph = document.querySelector(".reader-glyph[data-id=\"" + key + "\"]");
        if (glyph) {
          const rect = glyph.getBoundingClientRect();
          if (rect.width > 0 && rect.height > 0) return rect;
        }
        return null;
      }

      function layoutMarginCards() {
        if (!showMarginCards) {
          detachMarginObservers();
          clearMarginLayer();
          return;
        }
        ensureMarginObservers();
        const root = document.documentElement;
        const body = document.body;
        if (!body) return;
        const vw = root.clientWidth || window.innerWidth || 0;
        if (vw < 480) {
          clearMarginLayer();
          return;
        }
        root.classList.add("reader-margin-notes-on");
        const article = document.querySelector("#reader-md-article, #reader-html-article");
        const isMarkdown = !!article;
        const isTwoCol = isMarkdown
          ? getComputedStyle(article).columnCount === "2"
          : getComputedStyle(body).columnCount === "2";
        const desiredCol = isMarkdown ? (isTwoCol ? 1400 : 720) : (isTwoCol ? 920 : 680);
        const laneW = Math.min(230, Math.max(168, Math.floor(vw * 0.25)));
        const gap = 18;
        const edgePad = 14;
        const reserve = laneW + gap + edgePad;

        const bodyStyle = getComputedStyle(body);
        const naturalPadX = isMarkdown ? (parseFloat(bodyStyle.getPropertyValue("--page-margin")) || 48) : 0;
        const naturalContentW = Math.min(desiredCol, Math.max(240, vw - naturalPadX * 2));
        const naturalRightEdge = vw / 2 + naturalContentW / 2;
        const naturalRightSpace = vw - naturalRightEdge;

        if (naturalRightSpace >= reserve) {
          root.classList.remove("reader-margin-notes-shift");
        } else {
          const totalPair = desiredCol + reserve;
          const leftInset = Math.max(24, Math.floor((vw - totalPair) / 2));
          const colMax = Math.max(240, Math.min(desiredCol, vw - leftInset - reserve));
          if (isMarkdown) {
            root.style.setProperty("--reader-mn-left", Math.max(0, leftInset - 24) + "px");
            root.style.setProperty("--reader-mn-right", reserve + "px");
            root.style.setProperty("--reader-mn-maxw", (colMax + 36) + "px");
            root.style.setProperty("--reader-mn-pad-l", "24px");
            root.style.setProperty("--reader-mn-pad-r", "12px");
          } else {
            root.style.setProperty("--reader-mn-left", leftInset + "px");
            root.style.setProperty("--reader-mn-right", reserve + "px");
            root.style.setProperty("--reader-mn-maxw", colMax + "px");
            root.style.setProperty("--reader-mn-pad-l", "0px");
            root.style.setProperty("--reader-mn-pad-r", "0px");
          }
          root.classList.add("reader-margin-notes-shift");
        }

        const contentEl = article || body;
        const contentRight = contentEl.getBoundingClientRect().right;
        const cardLeft = Math.round(contentRight + gap);
        const cardWidth = Math.min(laneW, Math.floor(vw - cardLeft - edgePad));
        let layer = document.getElementById("reader-margin-layer");
        if (cardWidth < 130) {
          if (layer) layer.remove();
          return;
        }
        if (!layer) {
          layer = document.createElement("div");
          layer.id = "reader-margin-layer";
          layer.dataset.ttsExclude = "true";
          layer.setAttribute("aria-label", "Margin notes");
          root.appendChild(layer);
        }
        layer.innerHTML = "";
        root.style.setProperty("--reader-mn-fg", getComputedStyle(body).color);

        const nonEmptyCount = lastMarginNotes.filter(n => String(n.body || "").trim().length > 0).length;
        const items = [];
        lastMarginNotes.forEach((note, order) => {
          const text = String(note.body || "").trim();
          if (!text) return;
          const rect = anchorRectForNote(note.id);
          if (!rect) return;
          const card = document.createElement("button");
          card.type = "button";
          card.className = "reader-margin-note";
          card.dataset.id = note.id;
          card.dataset.ttsExclude = "true";
          card.setAttribute("aria-label", text);
          card.title = text;
          card.style.setProperty("--hl-color", note.color || "#888");
          card.style.left = cardLeft + "px";
          card.style.width = cardWidth + "px";

          const bodySpan = document.createElement("span");
          bodySpan.className = "reader-margin-body";
          bodySpan.textContent = text;

          let cueEl = null;
          if (note.ai) {
            cueEl = document.createElement("span");
            cueEl.className = "reader-margin-cue";
            cueEl.textContent = "AI";
            card.appendChild(cueEl);
          }
          card.appendChild(bodySpan);
          card.addEventListener("mouseenter", () => setLinkedHighlight(note.id, true));
          card.addEventListener("mouseleave", () => setLinkedHighlight(note.id, false));
          card.addEventListener("focus", () => setLinkedHighlight(note.id, true));
          card.addEventListener("blur", () => setLinkedHighlight(note.id, false));
          layer.appendChild(card);
          items.push({ el: card, note, cueEl, bodySpan, desiredTop: rect.top + window.scrollY, order });
        });

        if (!items.length) {
          const empty = document.createElement("div");
          empty.className = "reader-margin-empty";
          empty.dataset.ttsExclude = "true";
          empty.style.left = cardLeft + "px";
          empty.style.width = cardWidth + "px";
          empty.style.top = "28px";
          const title = document.createElement("div");
          title.className = "reader-margin-empty-title";
          const detail = document.createElement("div");
          detail.className = "reader-margin-empty-detail";
          if (nonEmptyCount === 0) {
            title.textContent = "No notes yet";
            detail.textContent = "Select text, then press ⇧⌘N.";
          } else {
            title.textContent = "No notes in this section";
            detail.textContent = nonEmptyCount + (nonEmptyCount === 1 ? " note" : " notes") + " elsewhere in this book.";
          }
          empty.appendChild(title);
          empty.appendChild(detail);
          layer.appendChild(empty);
          return;
        }

        items.sort((a, b) => a.desiredTop - b.desiredTop || a.order - b.order);
        const stackPass = () => {
          let nextTop = 8;
          let addedCue = false;
          for (const entry of items) {
            const top = Math.max(entry.desiredTop, nextTop);
            if (!entry.cueEl && (top - entry.desiredTop) >= 18) {
              const q = String(entry.note.quote || "").trim();
              if (q) {
                const cue = document.createElement("span");
                cue.className = "reader-margin-cue";
                cue.textContent = "“" + q + "”";
                entry.el.insertBefore(cue, entry.bodySpan);
                entry.cueEl = cue;
                addedCue = true;
              }
            }
            entry.el.style.top = Math.round(top) + "px";
            nextTop = top + entry.el.offsetHeight + 10;
          }
          return addedCue;
        };
        if (stackPass()) stackPass();
      }

      function setLinkedHighlight(id, active) {
        const key = CSS.escape(id);
        document.querySelectorAll("span[data-annotation-id=\"" + key + "\"]").forEach(el => {
          el.classList.toggle("reader-hl-linked", active);
        });
      }

      if (!window.__readerMarginHoverInstalled) {
        window.__readerMarginHoverInstalled = true;
        let activeHighlightID = null;
        document.addEventListener("mouseover", event => {
          if (!showMarginCards) {
            activeHighlightID = null;
            return;
          }
          const span = event.target && event.target.closest ? event.target.closest("span[data-annotation-id]") : null;
          const nextID = span ? span.dataset.annotationId : null;
          if (nextID === activeHighlightID) return;
          if (activeHighlightID) {
            const prev = document.querySelector(".reader-margin-note[data-id=\"" + CSS.escape(activeHighlightID) + "\"]");
            if (prev) prev.classList.remove("is-linked");
          }
          activeHighlightID = nextID;
          if (activeHighlightID) {
            const next = document.querySelector(".reader-margin-note[data-id=\"" + CSS.escape(activeHighlightID) + "\"]");
            if (next) next.classList.add("is-linked");
          }
        }, true);
      }

      window.readerLayoutMarginNotes = layoutMarginCards;

      // A compact pill right after the last painted span of the note's highlight, so it reads as
      // part of the passage. A note without a painted highlight falls back to its ranked occurrence.
      // When `showCards` is true, editorial margin cards are also rendered beside the reading column.
      window.readerMarginNotes = function (notes, showCards) {
        lastMarginNotes = notes || [];
        if (typeof showCards === "boolean") showMarginCards = showCards;
        document.querySelectorAll(".reader-glyph").forEach(node => node.remove());
        document.querySelectorAll(".reader-noted").forEach(node => node.classList.remove("reader-noted"));
        const index = pageIndex();
        lastMarginNotes.forEach(note => {
          const spans = document.querySelectorAll("span[data-annotation-id=\"" + CSS.escape(note.id) + "\"]");
          let anchor = spans[spans.length - 1];
          spans.forEach(span => span.classList.add("reader-noted"));
          if (!anchor) {
            const ranked = rankedOccurrences(index, note);
            const found = ranked.length ? ranked[0].slices : null;
            if (!found) return;
            anchor = index.nodes[found[found.length - 1].node];
          }
          const mark = document.createElement("button");
          mark.type = "button";
          mark.className = "reader-glyph";
          mark.dataset.id = note.id;
          mark.dataset.ttsExclude = "true";
          mark.setAttribute("aria-label", "Open note");
          mark.innerHTML = NOTE_ICON;
          mark.title = (note.body || "").split("\n")[0];
          anchor.after(mark);
        });
        layoutMarginCards();
        refreshNoteAnchor();
        if (window.readerTTSInvalidate) window.readerTTSInvalidate();
      };

      // The on-screen box of a highlight in viewport CSS pixels, or of its note pill when the
      // highlight is not painted. A highlight that is scrolled out of view is brought to the middle.
      function noteParts(id) {
        const key = CSS.escape(id);
        const nodes = [...document.querySelectorAll("span[data-annotation-id=\"" + key + "\"]")];
        return nodes.length ? nodes : [...document.querySelectorAll(".reader-glyph[data-id=\"" + key + "\"]")];
      }
      window.readerHighlightRect = function (id, reveal = true, nodes = noteParts(id)) {
        if (!nodes.length) return null;
        const onScreen = rect => rect.width > 0 && rect.height > 0 && rect.bottom > 0 && rect.top < window.innerHeight && rect.right > 0 && rect.left < window.innerWidth;
        const lines = () => nodes.flatMap(node => [...node.getClientRects()]).filter(onScreen);
        let visible = lines();
        if (!visible.length) {
          if (!reveal) return null;
          nodes[0].scrollIntoView({ block: "center", behavior: "instant" });
          nodes = noteParts(id);
          visible = lines();
          if (!visible.length) return null;
        }
        const left = Math.min(...visible.map(r => r.left)), top = Math.min(...visible.map(r => r.top));
        const right = Math.max(...visible.map(r => r.right)), bottom = Math.max(...visible.map(r => r.bottom));
        // A passage that fills the page is anchored by its last visible line.
        if (bottom - top > window.innerHeight * 0.5) {
          const last = visible[visible.length - 1];
          return { x: last.left, y: last.top, width: last.width, height: last.height };
        }
        return { x: left, y: top, width: right - left, height: bottom - top };
      };

      window.readerNoteAnchor = (id, reveal = true, nodes) => {
        const rect = window.readerHighlightRect(id, reveal, nodes);
        window.readerPositionCard?.(id, nodes || noteParts(id), rect);
        const column = document.getElementById("reader-margin-layer")?.firstElementChild;
        const marginX = column ? column.getBoundingClientRect().left : null;
        return {kind: "note-anchor", id, rect, marginX};
      };

      // Tracking never scrolls the page. Include horizontal scrolling inside
      // tables and code blocks, and remeasure after fonts or images reflow it.
      let refreshNoteAnchor = () => {};
      let stopNoteTracking = () => {};
      window.readerTrackNote = id => {
        stopNoteTracking();
        window.readerBeginCard?.(id);
        if (!id) return;
        let frame = 0, last, nodes = noteParts(id);
        refreshNoteAnchor = () => {
          if (frame) return;
          frame = requestAnimationFrame(() => {
            frame = 0;
            if (!nodes.length || nodes.some(node => !node.isConnected)) nodes = noteParts(id);
            const anchor = window.readerNoteAnchor(id, false, nodes);
            const key = JSON.stringify([anchor, window.innerWidth, window.innerHeight]);
            if (key === last) return;
            last = key;
            window.webkit.messageHandlers.reader.postMessage(anchor);
          });
        };
        const observer = new ResizeObserver(refreshNoteAnchor);
        observer.observe(document.body);
        window.addEventListener("scroll", refreshNoteAnchor, true);
        window.addEventListener("resize", refreshNoteAnchor);
        stopNoteTracking = () => {
          observer.disconnect();
          window.removeEventListener("scroll", refreshNoteAnchor, true);
          window.removeEventListener("resize", refreshNoteAnchor);
          cancelAnimationFrame(frame);
          refreshNoteAnchor = () => {};
          stopNoteTracking = () => {};
        };
        refreshNoteAnchor();
      };

      let flashSpanTimer = 0;
      let flashedHighlightSpans = [];

      function clearHighlightPulse() {
        if (flashSpanTimer) { clearTimeout(flashSpanTimer); flashSpanTimer = 0; }
        for (const el of flashedHighlightSpans) el.classList.remove("reader-hl-flash");
        flashedHighlightSpans = [];
      }

      function pulseHighlightSpans(spans) {
        clearHighlightPulse();
        if (!spans.length) return;
        for (const el of spans) el.classList.remove("reader-hl-flash");
        void spans[0].offsetWidth;
        for (const el of spans) el.classList.add("reader-hl-flash");
        flashedHighlightSpans = spans;
        flashSpanTimer = setTimeout(clearHighlightPulse, 950);
      }

      function openAncestorDetails(el) {
        let opened = false;
        for (let cur = el; cur; cur = cur.parentElement) {
          if (cur.tagName === "DETAILS" && !cur.open) { cur.open = true; opened = true; }
        }
        if (opened && window.__readerInvalidateSectionMetrics) window.__readerInvalidateSectionMetrics();
      }

      function scrollTargetIntoComfortBand(el) {
        if (!el || !el.getBoundingClientRect) return;
        const rect = el.getBoundingClientRect();
        if (rect.width === 0 && rect.height === 0) return;
        const vh = window.innerHeight || document.documentElement.clientHeight || 0;
        const pad = Math.min(64, Math.max(24, vh * 0.1));
        if (rect.top >= pad && rect.bottom <= vh - pad) return;
        const targetTop = Math.max(0, (window.scrollY || 0) + rect.top - Math.max((vh - rect.height) / 2, pad));
        window.scrollTo({ top: targetTop, left: 0, behavior: "auto" });
      }

      function matchQuoteInRoot(root, mark) {
        const index = pageIndex(root);
        const runs = rankedOccurrences(index, mark);
        if (!runs.length) return null;
        return { index, slices: runs[0].slices };
      }

      function paintedHighlightSpansForSlices(index, slices) {
        const ids = new Set();
        for (const slice of slices) {
          const node = index.nodes[slice.node];
          const hl = node && node.parentElement && node.parentElement.closest("span[data-annotation-id]");
          if (hl && hl.dataset.annotationId) ids.add(hl.dataset.annotationId);
        }
        if (ids.size !== 1) return null;
        const id = [...ids][0];
        const spans = [...document.querySelectorAll('span[data-annotation-id="' + CSS.escape(id) + '"]')];
        return spans.length ? spans : null;
      }

      function revealAndFlashMatch(match) {
        const { index, slices } = match;
        const existingSpans = paintedHighlightSpansForSlices(index, slices);
        if (existingSpans) {
          openAncestorDetails(existingSpans[0]);
          scrollTargetIntoComfortBand(existingSpans[0]);
          pulseHighlightSpans(existingSpans);
          return true;
        }
        const firstEl = index.nodes[slices[0].node] && index.nodes[slices[0].node].parentElement;
        if (firstEl) openAncestorDetails(firstEl);
        const spans = slices.flatMap(slice => {
          const node = index.nodes[slice.node];
          const parent = node.parentElement;
          if (!parent || parent.closest("math") || (!node.nodeValue.slice(slice.from, slice.to).trim() && parent.matches(CONTAINERS))) return [];
          return wrap(node, [{ from: slice.from, to: slice.to, className: "reader-flash" }]);
        });
        const target = spans[0] || firstEl;
        if (target) scrollTargetIntoComfortBand(target);
        if (spans.length) {
          if (window.readerTTSInvalidate) window.readerTTSInvalidate();
          setTimeout(() => {
            spans.forEach(unwrap);
            if (window.readerTTSInvalidate) window.readerTTSInvalidate();
          }, 1200);
        }
        return !!target;
      }

      // Single atomic reveal for highlights, notes, words, and deep links.
      // Priority: 1) painted span[data-annotation-id] / .reader-glyph, 2) section-scoped quote
      // with prefix/suffix, 3) whole-document quote with prefix/suffix, 4) anchor heading/section.
      window.readerRevealTarget = function (opts) {
        opts = opts || {};
        if (window.readerTTSStopScroll) window.readerTTSStopScroll();
        let found = false;
        if (opts.id) {
          const key = CSS.escape(String(opts.id));
          const spans = [...document.querySelectorAll('span[data-annotation-id="' + key + '"]')];
          if (spans.length) {
            openAncestorDetails(spans[0]);
            scrollTargetIntoComfortBand(spans[0]);
            pulseHighlightSpans(spans);
            found = true;
          } else {
            const glyph = document.querySelector('.reader-glyph[data-id="' + key + '"]');
            if (glyph) {
              openAncestorDetails(glyph);
              scrollTargetIntoComfortBand(glyph);
              found = true;
            }
          }
        }
        if (!found && opts.quote) {
          const mark = { quote: opts.quote, prefix: opts.prefix || "", suffix: opts.suffix || "" };
          let match = null;
          if (typeof opts.sectionIndex === "number" && Number.isFinite(opts.sectionIndex)) {
            const sec = document.querySelector('section[data-tts-section="' + opts.sectionIndex + '"], section[data-index="' + opts.sectionIndex + '"]');
            if (sec) match = matchQuoteInRoot(sec, mark);
          }
          if (!match) match = matchQuoteInRoot(document.body, mark);
          if (match) found = revealAndFlashMatch(match);
        }
        if (!found && opts.anchor) {
          const anchor = String(opts.anchor);
          const el = document.getElementById(anchor) || document.querySelector('section[data-anchor="' + CSS.escape(anchor) + '"]');
          if (el) {
            openAncestorDetails(el);
            el.scrollIntoView({ behavior: "auto", block: "start" });
            found = true;
          }
        }
        const state = window.readerCurrentScrollState ? window.readerCurrentScrollState() : { index: opts.sectionIndex ?? 0, scrollY: 0 };
        return { found, index: state.index, scrollY: state.scrollY };
      };

      window.readerFlash = function (quote) {
        window.readerRevealTarget({ quote });
      };

      // The text of `root` laid out like the parsed book text that re-anchoring searches:
      // one newline between blocks, a tab between cells. Also finds `range` in it.
      function contextOf(root, range) {
        let text = "", start = null, end = null;
        const breakLine = mark => {
          text = text.replace(/ +$/, "");
          if (text && !text.endsWith("\n") && !text.endsWith("\t")) text += mark;
        };
        (function walk(parent, pre) {
          for (let child = parent.firstChild; child; child = child.nextSibling) {
            if (child.nodeType === 3) {
              // Source line wraps outside <pre> are spaces.
              const flatten = value => pre ? value : value.replace(/[ \t]*[\r\n]\s*/g, " ");
              let value = flatten(child.nodeValue);
              let lead = 0;
              if (!pre && (!text || /[\n\t]$/.test(text))) {
                lead = value.length - value.replace(/^\s+/, "").length;
                value = value.slice(lead);
              }
              if (range.intersectsNode(child)) {
                const from = child === range.startContainer ? range.startOffset : 0;
                const to = child === range.endContainer ? range.endOffset : child.nodeValue.length;
                if (to > from && value) {
                  const place = offset => text.length + Math.min(Math.max(flatten(child.nodeValue.slice(0, offset)).length - lead, 0), value.length);
                  if (start === null) start = place(from);
                  end = place(to);
                }
              }
              text += value;
            } else if (child.nodeType === 1 && !child.matches(SKIP + ", .md-code-lang, .footnote-ref")) {
              const name = child.localName;
              if (name === "br") { text = text.replace(/ +$/, "") + "\n"; continue; }
              const cell = name === "td" || name === "th";
              const block = BLOCKS.has(name);
              if (cell) { if (child.previousElementSibling) text += "\t"; }
              else if (block) breakLine("\n");
              walk(child, pre || name === "pre");
              if (block && !cell) breakLine("\n");
            }
          }
        })(root, !!(root.closest && root.closest("pre")));
        // The parsed text of a section has no trailing line break.
        text = text.replace(/\n+$/, "");
        return start === null ? null : { text, start: Math.min(start, text.length), end: Math.min(end, text.length) };
      }

      window.readerSelection = function () {
        const sel = document.getSelection();
        if (!sel || sel.rangeCount === 0 || sel.isCollapsed) return null;
        const text = sel.toString();
        const range = sel.getRangeAt(0);
        // The offset is the range's own, so two equal words in one text node get different locations.
        // When a selection falls inside an injected `.reader-hl-*` span, measure from the enclosing
        // non-highlight parent so re-selecting an existing highlight produces the same EPUB CFI.
        let start = range.startContainer.nodeType === 3 ? range.startOffset : 0;
        const startEl = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
        const hlSpan = startEl && startEl.closest ? startEl.closest('span[class^="reader-hl-"]') : null;
        if (hlSpan && hlSpan.parentElement) {
          const pre = document.createRange();
          pre.selectNodeContents(hlSpan.parentElement);
          pre.setEnd(range.startContainer, range.startOffset);
          start = pre.toString().length;
        }
        const host = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
        const selector = "section[id^='spine-'], section[data-tts-section]";
        const section = host && host.closest ? host.closest(selector) : null;
        const index = section ? Number(section.dataset.index || section.dataset.ttsSection || 0) : 0;
        const box = range.getBoundingClientRect();
        let offset = start;
        if (section && section.dataset.anchor) {
          const before = document.createRange();
          before.selectNodeContents(section);
          before.setEnd(range.startContainer, range.startOffset);
          offset = before.toString().length;
        }
        const root = section && section.contains(range.startContainer) && section.contains(range.endContainer) ? section : document.body;
        const context = contextOf(root, range);
        let prefix = "", suffix = "", sentence = text;
        if (context) {
          // Never keep half of a surrogate pair at a cut.
          prefix = context.text.slice(Math.max(0, context.start - 40), context.start).replace(/^[\uDC00-\uDFFF]/, "");
          suffix = context.text.slice(context.end, context.end + 40).replace(/[\uD800-\uDBFF]$/, "");
          const from = context.text.lastIndexOf("\n", context.start - 1) + 1;
          const to = context.text.indexOf("\n", context.end);
          sentence = context.text.slice(from, to < 0 ? context.text.length : to).trim() || text;
        }
        const tts = window.readerTTSSelectionStart ? window.readerTTSSelectionStart() : null;
        return { text, index, tts, rect: { x: box.left, y: box.top, width: box.width, height: box.height }, prefix, suffix, sentence, cfi: section && section.dataset.anchor ? "mdloc(s=" + index + ",a=" + section.dataset.anchor + ",o=" + offset + ",e=" + (offset + text.length) + ")" : "epubcfi(/6/" + ((index + 1) * 2) + "!/4,/1:" + start + ",/1:" + (start + text.length) + ")" };
      };
    })();

    // While Read Aloud is open, a plain click moves the voice there; a drag still selects.
    (function () {
      if (window.__readerTTSPointerInstalled) return;
      window.__readerTTSPointerInstalled = true;
      const CONTROLS = "a, button, input, textarea, select, summary, .reader-glyph, .reader-note-pill, .reader-margin-note, .reader-copy, .reader-copy-btn";
      const SLOP = 6;
      let down = null, swallowClick = false;
      const release = () => { window.__readerTTSPointerDown = false; };
      window.addEventListener("mousedown", event => {
        down = null;
        swallowClick = false;
        if (!window.__readerTTSActive || event.button !== 0 || event.ctrlKey) return;
        down = { x: event.clientX, y: event.clientY };
        window.__readerTTSPointerDown = true;
        // Stops a follow-scroll glide where it is.
        if (window.readerTTSStopScroll) window.readerTTSStopScroll();
      }, true);
      // A release outside the page or into a menu sends no mouseup here.
      window.addEventListener("blur", release);
      window.addEventListener("contextmenu", release, true);
      window.addEventListener("mousemove", event => { if (!(event.buttons & 1)) release(); }, true);
      // Runs before the document's mouseup, which then finds no selection to show a bar for.
      window.addEventListener("mouseup", event => {
        if (event.button !== 0) return;
        const start = down;
        down = null;
        release();
        if (!start || !window.__readerTTSActive || !window.readerTTSOffsetAt) return;
        if (event.detail !== 1 || event.shiftKey || event.metaKey || event.ctrlKey || event.altKey) return;
        if (Math.hypot(event.clientX - start.x, event.clientY - start.y) > SLOP) return;
        const target = event.target && event.target.nodeType === 1 ? event.target : event.target && event.target.parentElement;
        if (!target || target.closest(CONTROLS)) return;
        // A click inside the selection collapses it only after this event.
        window.getSelection().removeAllRanges();
        const found = window.readerTTSOffsetAt(event.clientX, event.clientY);
        if (!found || !found.hit || !found.text.trim()) return;
        // A highlight under the pointer must not also open its note.
        swallowClick = true;
        window.webkit.messageHandlers.reader.postMessage({
          kind: "tts-click-seek", position: found.position, sectionIndex: found.sectionIndex,
          text: found.text, prefix: found.prefix, suffix: found.suffix
        });
      }, true);
      window.addEventListener("click", event => {
        if (swallowClick) event.stopPropagation();
        swallowClick = false;
      }, true);
    })();
    """#

    /// Highlight hover and the inline note pill. Shared by the EPUB page and the Markdown page.
    static let css = #"""
    span[class^="reader-hl-"] { cursor: pointer; border-radius: 2px; transition: filter 0.12s ease; }
    span[class^="reader-hl-"]:hover, span[class^="reader-hl-"].reader-hl-linked { filter: brightness(0.90); }
    @media (prefers-color-scheme: dark) { span[class^="reader-hl-"]:hover, span[class^="reader-hl-"].reader-hl-linked { filter: brightness(1.18); } }
    @keyframes reader-hl-pulse {
      0% { box-shadow: 0 0 0 2px color-mix(in srgb, var(--accent, #007aff) 75%, transparent); filter: brightness(0.88); }
      65% { box-shadow: 0 0 0 2px color-mix(in srgb, var(--accent, #007aff) 45%, transparent); filter: brightness(0.93); }
      100% { box-shadow: 0 0 0 0 transparent; filter: none; }
    }
    span[class^="reader-hl-"].reader-hl-flash { animation: reader-hl-pulse 0.9s ease-out; }
    span.reader-noted { text-decoration: underline 1px currentColor; text-underline-offset: 3px; }
    .reader-glyph {
      display: inline-flex; align-items: center; justify-content: center; float: none;
      width: 15px; height: 15px; margin: 0 0 0 3px; padding: 0; box-sizing: border-box;
      vertical-align: super; line-height: 1; border-radius: 999px; cursor: pointer;
      border: 1px solid currentColor;
      background: #e2eee9;
      color: #21584d;
    }
    @media (prefers-color-scheme: dark) {
      .reader-glyph { color: #b4e5d7; background: #233e3a; }
    }
    .reader-glyph:hover, .reader-glyph:focus-visible { outline: 2px solid currentColor; outline-offset: 1px; }
    .reader-glyph svg { width: 9px; height: 9px; fill: none; stroke: currentColor; stroke-width: 1.6; }
    html.reader-margin-notes-on { position: relative; }
    html.reader-margin-notes-shift body {
      box-sizing: border-box !important;
      margin-left: var(--reader-mn-left, 24px) !important;
      margin-right: var(--reader-mn-right, 220px) !important;
      max-width: var(--reader-mn-maxw, 680px) !important;
      padding-left: var(--reader-mn-pad-l, 0px) !important;
      padding-right: var(--reader-mn-pad-r, 0px) !important;
    }
    #reader-margin-layer {
      position: absolute; top: 0; left: 0; width: 0; height: 0;
      pointer-events: none; z-index: 50;
    }
    .reader-margin-note {
      position: absolute; pointer-events: auto; box-sizing: border-box;
      display: flex; flex-direction: column; gap: 3px;
      margin: 0; padding: 4px 6px 4px 10px; text-align: left;
      font: italic 14px/1.45 Georgia, serif;
      color: var(--reader-mn-fg, inherit);
      background: transparent;
      border: 0;
      border-left: 2px solid color-mix(in srgb, var(--hl-color, #888) 85%, transparent);
      border-radius: 0 4px 4px 0; cursor: pointer;
      transition: background 0.12s ease, border-color 0.12s ease;
    }
    .reader-margin-note:hover, .reader-margin-note.is-linked {
      background: color-mix(in srgb, var(--hl-color, #888) 10%, transparent);
      border-left-color: var(--hl-color, #888);
    }
    .reader-margin-note:focus-visible {
      outline: 1.5px solid var(--hl-color, #888);
      outline-offset: 2px;
      background: color-mix(in srgb, var(--hl-color, #888) 12%, transparent);
    }
    .reader-margin-cue {
      display: block; font: 11px/1.4 -apple-system, sans-serif;
      white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
    }
    .reader-margin-body {
      display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 5;
      overflow: hidden; overflow-wrap: anywhere; word-break: normal; white-space: pre-wrap;
    }
    .reader-margin-empty {
      position: absolute; pointer-events: none; box-sizing: border-box;
      padding: 4px 6px 4px 10px;
      font: 11px/1.45 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
      color: var(--fg-muted, var(--reader-mn-fg, inherit));
    }
    .reader-margin-empty-title { font-size: 11.5px; font-weight: 500; margin-bottom: 3px; }
    .reader-margin-empty-detail { font-size: 11px; }
    @media (prefers-reduced-motion: reduce) {
      span[class^="reader-hl-"], .reader-glyph, .reader-margin-note { transition: none; }
      span[class^="reader-hl-"].reader-hl-flash { animation: none; box-shadow: 0 0 0 2px color-mix(in srgb, var(--accent, #007aff) 65%, transparent); }
    }
    """#
}

/// The session's annotations as the page-side script takes them.
extension WebDocumentContainerViewController {
    func marginNoteScript() -> String {
        json(session.annotations.filter(\.hasNote).map { item -> [String: Any] in
            let rgb = HighlightPalette.rgb(item.color)
            let color = String(format: "#%02X%02X%02X", Int((rgb?.r ?? 0) * 255), Int((rgb?.g ?? 0) * 255), Int((rgb?.b ?? 0) * 255))
            let prefix = item.highlight?.prefix ?? item.note?.prefix ?? ""
            let suffix = item.highlight?.suffix ?? item.note?.suffix ?? ""
            var object: [String: Any] = [
                "id": item.id, "quote": item.quote, "body": item.body, "color": color,
                "prefix": prefix, "suffix": suffix, "ai": item.ai,
            ]
            if let cfi = item.cfi, let parsed = EPUBCFI(value: cfi), let spine = parsed.spineIndex {
                object["spine"] = spine
            } else if let cfi = item.cfi, let parsed = MarkdownAnchor(value: cfi) {
                object["spine"] = parsed.sectionIndex
            }
            return object
        })
    }

    /// Each highlight with the text around it, so a quote that repeats paints the right occurrence.
    func highlightScript() -> String {
        let bodies = Dictionary(session.notes.map { ($0.id, $0.body) }, uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(session.highlights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // HighlightPaint scopes each mark to its own chapter so a repeated quote paints once.
        return json(HighlightPaint.marks(for: session.highlights).compactMap { mark -> [String: Any]? in
            guard !mark.quote.isEmpty, let highlight = byID[mark.id] else { return nil }
            var object: [String: Any] = [
                "id": highlight.id, "quote": mark.quote, "color": mark.color,
                "prefix": mark.prefix, "suffix": mark.suffix, "hasNote": highlight.noteID != nil,
                "body": highlight.noteID.flatMap { bodies[$0] } ?? "",
            ]
            if let chapter = mark.chapter { object["chapter"] = chapter }
            if let spine = mark.spineIndex { object["spine"] = spine }
            return object
        })
    }
}
