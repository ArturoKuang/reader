import Foundation
import ReaderCore
import WebKit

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
        const nodes = [], runs = [], sections = new Map();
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
              const from = text.length;
              walk(child);
              if (child.localName === "section" && child.dataset.index) sections.set(Number(child.dataset.index), { from, to: text.length });
              if (block) gap = true;
            }
          }
        })(root || document.body);
        return { text, nodes, runs, sections };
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
      function* occurrenceRuns(index, quote, bounds) {
        const needle = normalize(quote);
        if (!needle) return;
        const limit = bounds ? bounds.to : index.text.length;
        for (let at = index.text.indexOf(needle, bounds ? bounds.from : 0); at >= 0 && at + needle.length <= limit; at = index.text.indexOf(needle, at + 1)) {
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

      function wholeWord(index, run) {
        const letter = /[\p{L}\p{N}]/u;
        return !letter.test(index.text[run.at - 1] || " ") && !letter.test(index.text[run.end] || " ");
      }

      function rankedOccurrences(index, mark) {
        const prefix = normalize(mark.prefix), suffix = normalize(mark.suffix);
        const bounds = index.sections.size && mark.spine != null ? index.sections.get(mark.spine) : null;
        // The chapter this belongs to is not on the page.
        if (index.sections.size && mark.spine != null && !bounds) return [];
        const runs = [...occurrenceRuns(index, mark.quote, bounds)].filter(run => inScope(index, mark, run) && (mark.kind !== "word" || wholeWord(index, run)));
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

      function wrappable(node, from, to, over) {
        const parent = node.parentElement;
        if (!parent || parent.closest(over ? "math" : "math, [class*='reader-hl']")) return false;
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

      // `over`: a line under the words, which may lie on a color or cross its edge.
      function paintLayer(marks, over) {
        if (!marks.length) return;
        const index = pageIndex();
        const claimed = new Map(); // node position -> pieces already taken
        marks.forEach(mark => {
          // The first occurrence that still has unpainted text gets this mark.
          for (const { slices } of rankedOccurrences(index, mark)) {
            const fresh = [];
            slices.forEach(slice => {
              let free = [[slice.from, slice.to]];
              (claimed.get(slice.node) || []).forEach(taken => {
                free = free.flatMap(([from, to]) => [[from, Math.min(to, taken.from)], [Math.max(from, taken.to), to]].filter(([a, b]) => b > a));
              });
              free.forEach(([from, to]) => {
                if (wrappable(index.nodes[slice.node], from, to, over)) fresh.push({ node: slice.node, from, to, id: mark.id, className: "reader-hl-" + (mark.kind || mark.color || 1) });
              });
            });
            if (!fresh.some(piece => index.nodes[piece.node].nodeValue.slice(piece.from, piece.to).trim())) {
              if (over) break;
              continue;
            }
            fresh.forEach(piece => {
              if (!claimed.has(piece.node)) claimed.set(piece.node, []);
              claimed.get(piece.node).push(piece);
            });
            break;
          }
        });
        claimed.forEach((pieces, node) => wrap(index.nodes[node], pieces));
      }

      window.readerPaint = function (marks) {
        const restore = rememberSelection();
        document.querySelectorAll("span[class^='reader-hl-']").forEach(unwrap);
        const all = marks || [];
        paintLayer(all.filter(mark => !mark.kind), false);
        paintLayer(all.filter(mark => mark.kind && mark.kind !== "word"), true);
        paintLayer(all.filter(mark => mark.kind === "word"), true);
        if (restore) restore();
        if (window.readerTTSInvalidate) window.readerTTSInvalidate();
        findEchoes();
      };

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

      const written = note => String(note.body || "").trim();

      // Making room for the notes may move line breaks, so the line being read is held in place.
      function layoutMarginCards() {
        const spot = window.scrollY > 0 ? document.caretRangeFromPoint(window.innerWidth / 2, window.innerHeight / 3) : null;
        if (spot && spot.startContainer.nodeType === 3 && spot.startOffset < spot.startContainer.length) spot.setEnd(spot.startContainer, spot.startOffset + 1);
        const top = () => spot && [...spot.getClientRects()][0]?.top;
        const before = top();
        layoutCards();
        const after = top();
        if (before != null && after != null && Math.abs(after - before) > 0.5) window.scrollBy({ top: after - before, behavior: "instant" });
        placeSquares();
      }

      function layoutCards() {
        // An empty lane would only take room from the page.
        if (!showMarginCards || !lastMarginNotes.some(written)) {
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
        const items = [];
        lastMarginNotes.forEach((note, order) => {
          const text = written(note);
          if (!text) return;
          const rect = anchorRectForNote(note.id);
          if (!rect) return;
          const card = document.createElement("button");
          card.type = "button";
          card.className = "reader-margin-note";
          if (note.concealed) card.style.visibility = "hidden";
          card.dataset.id = note.id;
          card.dataset.ttsExclude = "true";
          card.setAttribute("aria-label", text);
          card.title = text;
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

      // The line under the words shows where a note is. The keyboard and VoiceOver reach it through
      // a button after its last word, which a note without painted words has at its ranked occurrence.
      // When `showCards` is true, the notes are also shown beside the reading column.
      window.readerMarginNotes = function (notes, showCards) {
        lastMarginNotes = notes || [];
        if (typeof showCards === "boolean") showMarginCards = showCards;
        document.querySelectorAll(".reader-glyph").forEach(node => node.remove());
        document.querySelectorAll(".reader-noted").forEach(node => node.classList.remove("reader-noted"));
        const index = pageIndex();
        lastMarginNotes.forEach(note => {
          const spans = document.querySelectorAll("span[data-annotation-id=\"" + CSS.escape(note.id) + "\"]");
          let anchor = spans[spans.length - 1];
          spans.forEach(span => { if (!span.matches(".reader-hl-dot")) span.classList.add("reader-noted"); });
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
          if (!note.concealed) mark.title = written(note).split("\n")[0];
          anchor.after(mark);
        });
        layoutMarginCards();
        refreshNoteAnchor();
        if (window.readerTTSInvalidate) window.readerTTSInvalidate();
      };

      // Small squares in the left margin, drawn outside the book's own elements. A filled one is a
      // note on a whole passage. Beside a hollow one, the line touches a note from somewhere else.
      const BLOCK = "p, li, blockquote, h1, h2, h3, h4, h5, h6, td, th, dd, dt, figcaption, pre";
      let echoes = [], squaresFrame = 0, squaresWatch = null;
      window.readerEchoes = found => {
        echoes = found || [];
        findEchoes();
        placeSquares();
      };
      const schedulePlacing = () => {
        if (!squaresFrame) squaresFrame = requestAnimationFrame(() => { squaresFrame = 0; placeSquares(); });
      };

      // Painting splits text nodes, so the sentences are found again after it.
      function findEchoes() {
        CSS.highlights?.delete("reader-echo");
        if (!echoes.length) return;
        const index = pageIndex();
        for (const echo of echoes) {
          const slices = rankedOccurrences(index, echo)[0]?.slices;
          echo.range = null;
          if (!slices) continue;
          const last = slices[slices.length - 1];
          echo.range = document.createRange();
          echo.range.setStart(index.nodes[slices[0].node], slices[0].from);
          echo.range.setEnd(index.nodes[last.node], last.to);
        }
      }

      // Where the line `range` starts on begins, even when the range starts partway along it.
      function lineStart(range) {
        const boxes = [...range.getClientRects()].filter(box => box.width > 0.5 && box.height > 0.5);
        let line = boxes[0];
        if (!line) return null;
        // Beside a large first letter, the words next to it say where the line is.
        if (boxes[1] && boxes[1].top < line.bottom && boxes[1].height < line.height * 0.7) line = boxes[1];
        const middle = (line.top + line.bottom) / 2;
        const from = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
        const block = from.closest(BLOCK);
        if (!block) return { left: boxes[0].left, middle };
        const parts = [...block.getClientRects()];
        const part = parts.find(box => box.left <= line.left + 1 && box.right >= line.left && box.top <= middle && box.bottom >= middle) || block.getBoundingClientRect();
        return { left: part.left + parseFloat(getComputedStyle(block).paddingLeft) - (block.matches("li") ? 14 : 0), middle };
      }

      function placeSquares() {
        const wanted = lastMarginNotes.filter(note => note.dot).flatMap(note => {
          const first = document.querySelector('span[data-annotation-id="' + CSS.escape(note.id) + '"]');
          if (!first || document.querySelector('.reader-margin-note[data-id="' + CSS.escape(note.id) + '"]')) return [];
          const range = document.createRange();
          range.selectNodeContents(first);
          return [{ id: note.id, range, label: written(note) }];
        }).concat(echoes.filter(echo => echo.range).map(echo => ({ id: echo.id, range: echo.range, label: echo.label, echo: true })));
        let layer = document.getElementById("reader-square-layer");
        if (!wanted.length) {
          layer?.remove();
          squaresWatch?.disconnect();
          squaresWatch = null;
          return;
        }
        if (!layer) {
          layer = document.createElement("div");
          layer.id = "reader-square-layer";
          layer.dataset.ttsExclude = "true";
          document.documentElement.appendChild(layer);
        }
        if (!squaresWatch) {
          squaresWatch = new ResizeObserver(schedulePlacing);
          squaresWatch.observe(document.body);
        }
        const origin = layer.getBoundingClientRect(), places = [];
        for (const { range } of wanted) {
          const line = lineStart(range);
          const place = line && { x: Math.max(line.left - 26 - origin.left, 0), y: line.middle - 11 - origin.top };
          while (place && places.some(other => other && Math.abs(other.x - place.x) < 12 && Math.abs(other.y - place.y) < 14)) place.y += 15;
          places.push(place);
        }
        layer.textContent = "";
        CSS.highlights?.delete("reader-echo");
        wanted.forEach(({ id, range, label, echo }, at) => {
          if (!places[at]) return;
          const square = document.createElement("button");
          square.type = "button";
          square.className = echo ? "reader-square reader-echo" : "reader-square";
          square.dataset.id = id;
          square.title = label;
          if (echo) square.setAttribute("aria-label", label);
          else { square.tabIndex = -1; square.setAttribute("aria-hidden", "true"); }
          square.style.left = places[at].x + "px";
          square.style.top = places[at].y + "px";
          if (echo && CSS.highlights) {
            square.addEventListener("mouseenter", () => CSS.highlights.set("reader-echo", new Highlight(range)));
            square.addEventListener("mouseleave", () => CSS.highlights.delete("reader-echo"));
          }
          square.addEventListener("click", event => {
            window.webkit.messageHandlers.reader.postMessage(echo ? window.readerTrace(id, square) : { kind: "note", id, option: !!event.altKey });
          });
          layer.appendChild(square);
        });
      }

      // Tells the app which earlier note or kept word was clicked, and where it is on screen.
      window.readerTrace = (id, element) => {
        const box = element.getClientRects()[0] || element.getBoundingClientRect();
        return { kind: "trace", id, rect: { x: box.left, y: box.top, width: box.width, height: box.height } };
      };

      // The on-screen box of a highlight in viewport CSS pixels, or of its note button when the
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

      // Brings a line to where `readerReportLine` looks first, but never the end of the chapter before it.
      function readOnFrom({ index, slices }) {
        const node = index.nodes[slices[0].node], range = document.createRange();
        openAncestorDetails(node.parentElement);
        range.setStart(node, slices[0].from);
        range.setEnd(node, slices[0].to);
        const line = range.getClientRects()[0] || range.getBoundingClientRect();
        const section = node.parentElement.closest("section[data-tts-section], section[data-index]");
        const top = Math.max(line.top - 48, section ? section.getBoundingClientRect().top : -Infinity);
        window.scrollTo({ top: Math.max(0, window.scrollY + top), left: 0, behavior: "auto" });
        return true;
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
          if (match) found = opts.readsOn ? readOnFrom(match) : revealAndFlashMatch(match);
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
        if (found && window.readerStopRestoring) window.readerStopRestoring();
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
        let hlSpan = startEl && startEl.closest ? startEl.closest('span[class^="reader-hl-"]') : null;
        while (hlSpan && hlSpan.parentElement && hlSpan.parentElement.matches('span[class^="reader-hl-"]')) hlSpan = hlSpan.parentElement;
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

    /// How highlights, notes and kept words look. Shared by the EPUB page and the Markdown page.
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
    body, body ~ div { --note-line: #efc441; --note-fill: #fff2bd; --note-text: #40360f; --note-muted: #6b5e20; --note-wash: rgba(255, 226, 122, .55); }
    body[data-theme="night"], body[data-theme="night"] ~ div { --note-line: #cfa836; --note-fill: #3d3516; --note-text: #f6eabb; --note-muted: #cfc08a; --note-wash: rgba(207, 168, 54, .34); }
    @media (prefers-color-scheme: dark) {
      body:not([data-theme="paper"], [data-theme="quiet"]), body:not([data-theme="paper"], [data-theme="quiet"]) ~ div { --note-line: #cfa836; --note-fill: #3d3516; --note-text: #f6eabb; --note-muted: #cfc08a; --note-wash: rgba(207, 168, 54, .34); }
    }
    span.reader-noted, span.reader-hl-note, span.reader-hl-word {
      text-decoration-line: underline; text-decoration-color: var(--note-line);
      text-decoration-thickness: 2.5px; text-underline-offset: 4px;
    }
    span.reader-hl-dot { cursor: inherit; }
    span.reader-hl-dot:hover { filter: none; }
    @keyframes reader-note-glow { 0%, 35% { background-color: var(--note-wash); } 100% { background-color: transparent; } }
    span:is(.reader-hl-note, .reader-hl-dot, .reader-hl-word).reader-hl-flash { animation: reader-note-glow 0.9s ease-out; }
    ::highlight(reader-echo) { background-color: rgba(255, 226, 122, .55); }
    .reader-glyph {
      position: absolute; width: 1px; height: 1px; margin: 0; padding: 0; border: 0;
      overflow: hidden; clip-path: inset(50%); background: var(--note-line);
    }
    .reader-glyph:focus-visible {
      width: 14px; height: 14px; margin: .3em 0 0 4px; border-radius: 4px; clip-path: none;
      outline: 2px solid currentColor; outline-offset: 1px;
    }
    #reader-square-layer { position: absolute; top: 0; left: 0; width: 0; height: 0; z-index: 39; }
    .reader-square {
      position: absolute; width: 22px; height: 22px; margin: 0; padding: 0; border: 0; background: none;
      display: grid; place-items: center; cursor: pointer; transition: opacity .2s;
    }
    .reader-square::before {
      content: ""; box-sizing: border-box; width: 7px; height: 7px; border-radius: 2px;
      background: var(--note-line); transition: transform .2s cubic-bezier(.2,.8,.2,1), background .2s;
    }
    .reader-square.reader-echo::before { width: 9px; height: 9px; border-radius: 3px; background: transparent; border: 2px solid var(--note-line); }
    .reader-square:hover::before, .reader-square:focus-visible::before { transform: scale(1.2); background: var(--note-line); }
    .reader-square:focus-visible { outline: 2px solid var(--note-line); border-radius: 6px; }
    html:is(.reader-helping, .reader-listening) .reader-echo { opacity: 0; visibility: hidden; }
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
      margin: 0; padding: 9px 12px; text-align: left;
      font: 13.5px/1.4 -apple-system, BlinkMacSystemFont, sans-serif;
      color: var(--note-text); background: var(--note-fill);
      border: 0; border-radius: 8px; cursor: pointer;
      box-shadow: inset 0 0 0 0 var(--note-line); transition: box-shadow 0.12s ease;
    }
    .reader-margin-note:hover, .reader-margin-note.is-linked { box-shadow: inset 0 0 0 1.5px var(--note-line); }
    .reader-margin-note:focus-visible { outline: 2px solid var(--note-line); outline-offset: 2px; }
    .reader-margin-cue {
      display: block; max-width: 100%; font-size: 11.5px; color: var(--note-muted);
      white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
    }
    .reader-margin-body {
      display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 5;
      overflow: hidden; overflow-wrap: anywhere; word-break: normal; white-space: pre-wrap;
    }
    @media (prefers-reduced-motion: reduce) {
      span[class^="reader-hl-"], .reader-square, .reader-square::before, .reader-margin-note { transition: none; }
      span[class^="reader-hl-"].reader-hl-flash { animation: none; box-shadow: 0 0 0 2px color-mix(in srgb, var(--accent, #007aff) 65%, transparent); }
    }
    """#
}

/// The session's annotations as the page-side script takes them.
extension WebDocumentContainerViewController {
    func marginNoteScript() -> String {
        json(session.annotations.filter(\.hasNote).map { item -> [String: Any] in
            let place = item.readingPosition
            var object: [String: Any] = [
                "id": item.id, "quote": item.quote, "body": NoteText(item.body).words,
                "prefix": place.prefix ?? "", "suffix": place.suffix ?? "", "ai": item.ai,
                "dot": item.highlight == nil && HelpSize.of(item.quote) == .argument,
                "concealed": session.learning.concealsMarginNote(item),
            ]
            object["spine"] = Self.section(of: item.cfi)
            return object
        })
    }

    /// Everything drawn on the words themselves: colors, the lines under notes, and kept words.
    /// Each has the text around it, so a quote that repeats is marked where it was selected.
    func highlightScript() -> String {
        // HighlightPaint scopes each mark to its own chapter so a repeated quote paints once.
        let colors = HighlightPaint.marks(for: session.highlights).map { mark -> [String: Any] in
            var object: [String: Any] = ["id": mark.id, "quote": mark.quote, "color": mark.color, "prefix": mark.prefix, "suffix": mark.suffix]
            object["chapter"] = mark.chapter
            object["spine"] = mark.spineIndex
            return object
        }
        let notes = session.annotations.filter { $0.hasNote && $0.highlight == nil && !$0.quote.isEmpty }.map { item -> [String: Any] in
            let place = item.readingPosition
            var object: [String: Any] = [
                "id": item.id, "quote": item.quote, "prefix": place.prefix ?? "", "suffix": place.suffix ?? "",
                // A line under a whole paragraph would be noise. Its note is a dot in the margin.
                "kind": HelpSize.of(item.quote) == .argument ? "dot" : "note",
            ]
            object["spine"] = Self.section(of: item.cfi)
            return object
        }
        let words = session.words.flatMap { word in
            word.lookups.filter { !$0.quote.isEmpty }.map { lookup -> [String: Any] in
                var object: [String: Any] = ["id": word.id, "quote": lookup.quote, "prefix": lookup.prefix, "suffix": lookup.suffix, "kind": "word"]
                object["spine"] = Self.section(of: lookup.cfi)
                return object
            }
        }
        return json(colors + notes + words)
    }

    /// Lines that touch a note from somewhere else.
    func echoScript() -> String {
        json(session.echoes.map { echo -> [String: Any] in
            ["id": echo.id, "quote": echo.quote, "spine": echo.place - 1, "label": echo.label(from: session.fingerprint)]
        })
    }

    private static func section(of cfi: String?) -> Int? {
        guard let cfi else { return nil }
        return EPUBCFI(value: cfi)?.spineIndex ?? MarkdownAnchor(value: cfi)?.sectionIndex
    }

    /// Shows the earlier note or kept word whose mark was clicked.
    func openTrace(_ id: String, at rect: WebCSSRect, in webView: WKWebView) {
        guard let window = view.window?.windowController as? ReaderWindowController else { return }
        let word = session.earlierNotes.first { $0.id == id && $0.word != nil }
        guard let note = word ?? session.echoes.first(where: { $0.id == id })?.note else { return }
        window.peek(note, in: self, relativeTo: viewRect(from: rect, in: webView), of: webView, atLine: word != nil)
    }
}
