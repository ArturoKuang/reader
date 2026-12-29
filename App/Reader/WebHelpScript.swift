import AppKit
import ReaderCore
import WebKit

/// The page-side half of the help card: where the passage is, room beside the text column,
/// the lit phrase, and step numbers in the margin. The book's own text is never changed.
enum WebHelpScript {
    static let source = #"""
    (() => {
      const SKIP = "script, style, noscript, template, .reader-glyph, .reader-copy, [data-tts-exclude=\"true\"]";
      const BLOCK = "p, li, blockquote, h1, h2, h3, h4, h5, h6, td, th, dd, dt, figcaption, pre";
      const calm = () => matchMedia("(prefers-reduced-motion: reduce)").matches;
      let held = null, marks = [], lane = 0, frame = 0, last = "", sliding = false;

      // The letters and digits of the text in `range`, each with the place it came from.
      function letters(range) {
        const root = range.commonAncestorContainer.nodeType === 3 ? range.commonAncestorContainer.parentNode : range.commonAncestorContainer;
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        const places = [];
        let text = "";
        while (walker.nextNode()) {
          const node = walker.currentNode;
          if (!range.intersectsNode(node) || node.parentElement?.closest(SKIP)) continue;
          const from = node === range.startContainer ? range.startOffset : 0;
          const to = node === range.endContainer ? range.endOffset : node.length;
          for (let at = from; at < to;) {
            const letter = String.fromCodePoint(node.data.codePointAt(at));
            for (const unit of fold(letter)) { text += unit; places.push([node, at, at + letter.length]); }
            at += letter.length;
          }
        }
        return { text, places };
      }
      const fold = value => value.normalize("NFKD").toLowerCase().replace(/[^\p{L}\p{N}]/gu, "").split("");

      function find(index, quote, from) {
        let start = -1, end = from;
        for (const part of quote.replaceAll("...", "…").split("…").map(part => fold(part).join("")).filter(Boolean)) {
          const at = index.text.indexOf(part, end);
          if (at < 0) return null;
          if (start < 0) start = at;
          end = at + part.length;
        }
        return start < 0 ? null : { start, end };
      }

      function rangeAt(index, start, end) {
        const range = document.createRange(), a = index.places[start], b = index.places[end - 1];
        range.setStart(a[0], a[1]);
        range.setEnd(b[0], b[2]);
        return range;
      }

      const boxes = range => [...range.getClientRects()].filter(box => box.width > 0.5 && box.height > 0.5);
      const plain = box => ({ x: box.left, y: box.top, width: box.right - box.left, height: box.bottom - box.top });
      const element = node => node.nodeType === 1 ? node : node.parentElement;
      const column = () => document.querySelector("#reader-md-article, #reader-html-article") || document.body;

      function columnEdges() {
        const target = column(), box = target.getBoundingClientRect(), style = getComputedStyle(target);
        return { left: box.left + parseFloat(style.paddingLeft), right: box.right - parseFloat(style.paddingRight) };
      }

      // The first line, out to where its text ends.
      function firstLine(range, first) {
        if (!first) return null;
        const block = element(range.startContainer)?.closest(BLOCK);
        const all = document.createRange();
        if (block) all.selectNodeContents(block);
        // The midpoint of a drop cap can fall between two lines of type.
        // Follow the first ordinary line so the connector clears its words.
        const initial = block?.firstElementChild;
        if (initial?.matches(".reader-initial") && range.intersectsNode(initial)) {
          all.setStartAfter(initial);
          first = boxes(all)[0] || first;
        }
        const line = { left: first.left, right: first.right, top: first.top, bottom: first.bottom };
        const middle = (first.top + first.bottom) / 2;
        for (const box of block ? boxes(all) : boxes(range)) {
          if (box.top < middle && box.bottom > middle && box.height < first.height * 2) line.right = Math.max(line.right, box.right);
        }
        return line;
      }

      function report() {
        if (!held || sliding) return;
        const parts = boxes(held), line = firstLine(held, parts[0]);
        const message = { kind: "help-place", line: null, passage: null, edge: columnEdges().right };
        if (parts.length && line) {
          message.line = plain(line);
          message.passage = plain({
            left: Math.min(...parts.map(box => box.left)), top: Math.min(...parts.map(box => box.top)),
            right: Math.max(...parts.map(box => box.right)), bottom: Math.max(...parts.map(box => box.bottom))
          });
        }
        const key = JSON.stringify([message, innerWidth, innerHeight]);
        if (key === last) return;
        last = key;
        window.webkit.messageHandlers.reader.postMessage(message);
      }

      const later = () => { if (!frame) frame = requestAnimationFrame(() => { frame = 0; number(); report(); }); };
      const watcher = new ResizeObserver(later);

      window.readerHelpBegin = quote => {
        window.readerHelpEnd();
        document.documentElement.classList.add("reader-helping");
        const selection = getSelection();
        if (selection.rangeCount && !selection.isCollapsed) {
          held = selection.getRangeAt(0).cloneRange();
        } else {
          // Help can also open with nothing selected on the page.
          const all = document.createRange();
          all.selectNodeContents(document.body);
          const index = letters(all), hit = find(index, quote, 0);
          held = hit && rangeAt(index, hit.start, hit.end);
        }
        if (!held) return false;
        watcher.observe(document.body);
        addEventListener("scroll", later, true);
        addEventListener("resize", resized);
        report();
        return true;
      };

      window.readerHelpEnd = () => {
        document.documentElement.classList.remove("reader-helping");
        held = null;
        marks = [];
        last = "";
        watcher.disconnect();
        removeEventListener("scroll", later, true);
        removeEventListener("resize", resized);
        CSS.highlights?.delete("reader-help-lit");
        document.getElementById("reader-help-layer")?.remove();
      };

      window.readerHelpMark = (quotes, numbered) => {
        if (!held) return;
        const index = letters(held);
        let from = 0;
        const hits = quotes.map(quote => {
          const hit = quote ? find(index, quote, from) : null;
          if (hit) from = hit.end;
          return hit;
        });
        marks = hits.map((hit, at) => {
          if (!hit) return null;
          // A step runs until the next one starts.
          const next = numbered ? hits.slice(at + 1).find(Boolean) : null;
          // The first step starts where the passage does, even if its quote skips a few words.
          const start = numbered && !hits.slice(0, at).some(Boolean) ? 0 : hit.start;
          return { range: rangeAt(index, start, numbered ? (next ? next.start : index.text.length) : hit.end), number: numbered ? at + 1 : 0 };
        });
        number();
      };

      function number() {
        const steps = marks.filter(mark => mark?.number);
        let layer = document.getElementById("reader-help-layer");
        if (!steps.length) { layer?.remove(); return; }
        if (!layer) {
          layer = document.createElement("div");
          layer.id = "reader-help-layer";
          layer.dataset.ttsExclude = "true";
          layer.setAttribute("aria-hidden", "true");
          document.documentElement.appendChild(layer);
        }
        layer.textContent = "";
        const origin = layer.getBoundingClientRect();
        let row = [];
        for (const step of steps) {
          const line = boxes(step.range)[0];
          const block = element(step.range.startContainer)?.closest(BLOCK) || column();
          if (!line) continue;
          const style = getComputedStyle(block), left = block.getBoundingClientRect().left + parseFloat(style.paddingLeft);
          const add = (name, x, y) => {
            const node = document.createElement("span");
            node.className = name;
            node.style.left = x - origin.left + "px";
            node.style.top = y - origin.top + "px";
            layer.appendChild(node);
            return node;
          };
          const height = line.bottom - line.top, middle = (line.top + line.bottom) / 2;
          if (line.left - left > height * 1.2) add("reader-help-tick", line.left - 2.5, line.top + height * .12).style.height = height * .76 + "px";
          const x = Math.max(left - (block.matches("li") ? 37 : 23), 2);
          // Steps that share a line stand side by side in the margin, never on the words.
          if (row.length && Math.abs(row[0].middle - middle) >= 12) row = [];
          for (const { node } of row) node.style.left = parseFloat(node.style.left) - 18 + "px";
          const node = add("reader-help-number", x, middle - 8);
          node.textContent = step.number;
          row.push({ node, middle });
        }
      }

      window.readerHelpLight = at => {
        const mark = at === null ? null : marks[at];
        if (!CSS.highlights) return;
        if (mark) CSS.highlights.set("reader-help-lit", new Highlight(mark.range)); else CSS.highlights.delete("reader-help-lit");
      };

      // Room for the card beside the text. The column keeps its width when the window allows it,
      // so no line breaks move. Otherwise it narrows, and the passage stays at its height.
      function fit() {
        const root = document.documentElement, body = document.body;
        root.classList.remove("reader-help-room");
        const width = root.clientWidth, now = columnEdges(), missing = lane - (width - now.right);
        if (getComputedStyle(column()).columnCount === "2" || missing <= 0) return 0;
        const box = body.getBoundingClientRect();
        let left = box.left - missing, right = width - box.right + missing;
        const keeps = now.left - missing >= 24;
        if (!keeps) {
          if (width < 940) return 0;
          left = box.left - now.left + 24;
        }
        root.style.setProperty("--reader-help-left", left + "px");
        root.style.setProperty("--reader-help-right", right + "px");
        root.style.setProperty("--reader-help-width", width - left - right + "px");
        root.classList.add("reader-help-room");
        return keeps ? missing : 0;
      }

      function change(update) {
        const spot = held || document.caretRangeFromPoint?.(innerWidth / 2, innerHeight / 2);
        const top = () => spot ? boxes(spot)[0]?.top ?? element(spot.startContainer)?.getBoundingClientRect().top : null;
        const before = top(), left = columnEdges().left;
        const same = document.body.getBoundingClientRect().width;
        update();
        // The notes beside the column stand where it ends, so they follow it back.
        window.readerLayoutMarginNotes?.();
        const after = top();
        if (before != null && after != null && Math.abs(after - before) > 0.5) scrollBy({ top: after - before, behavior: "instant" });
        window.__readerInvalidateSectionMetrics?.();
        number();
        report();
        const moved = left - columnEdges().left;
        if (Math.abs(moved) < 1 || Math.abs(document.body.getBoundingClientRect().width - same) > 0.5 || calm()) return;
        // The text is already in its new place. This only shows it getting there.
        sliding = true;
        const options = { duration: 260, easing: "cubic-bezier(.2,.8,.2,1)" };
        const from = [{ transform: "translateX(" + moved + "px)" }, { transform: "none" }];
        for (const id of ["reader-help-layer", "reader-square-layer"]) document.getElementById(id)?.animate(from, options);
        const slide = document.body.animate(from, options);
        slide.onfinish = slide.oncancel = () => { sliding = false; later(); };
      }

      const resized = () => { if (lane) fit(); later(); };

      window.readerHelpRoom = wanted => {
        if (!!wanted === !!lane) return;
        lane = wanted;
        document.documentElement.classList.toggle("reader-help-open", !!lane);
        change(() => lane ? fit() : document.documentElement.classList.remove("reader-help-room"));
      };

      window.readerSelectParagraph = () => {
        const selection = getSelection();
        if (!selection.rangeCount) return;
        const range = selection.getRangeAt(0).cloneRange();
        const block = node => element(node)?.closest(BLOCK);
        const first = block(range.startContainer), final = block(range.endContainer) || first;
        if (!first) return;
        range.setStart(first, 0);
        range.setEnd(final, final.childNodes.length);
        selection.removeAllRanges();
        selection.addRange(range);
        const value = window.readerSelection();
        if (value) window.webkit.messageHandlers.reader.postMessage(value);
      };
    })();
    """#

    static let css = #"""
    ::highlight(reader-help-lit) { background-color: rgba(201, 61, 40, .15); }
    #reader-help-layer { position: absolute; top: 0; left: 0; width: 0; height: 0; pointer-events: none; z-index: 40; --tutor: #c93d28; }
    .reader-help-number {
      position: absolute; width: 16px; height: 16px; border-radius: 50%; background: var(--tutor); color: #fff;
      font: 600 10.5px/16px -apple-system, sans-serif; text-align: center;
    }
    .reader-help-tick { position: absolute; width: 2px; border-radius: 1px; background: var(--tutor); }
    html.reader-help-room body {
      box-sizing: border-box !important; margin-left: var(--reader-help-left) !important;
      margin-right: var(--reader-help-right) !important; max-width: var(--reader-help-width) !important;
    }
    html.reader-help-open #reader-margin-layer { visibility: hidden; }
    body[data-theme="night"] ~ #reader-help-layer { --tutor: #ff7c65; }
    body[data-theme="night"] ~ #reader-help-layer .reader-help-number { color: #1c1c1e; }
    @media (prefers-color-scheme: dark) {
      body:not([data-theme="paper"], [data-theme="quiet"]) ~ #reader-help-layer { --tutor: #ff7c65; }
      body:not([data-theme="paper"], [data-theme="quiet"]) ~ #reader-help-layer .reader-help-number { color: #191918; }
      ::highlight(reader-help-lit) { background-color: rgba(255, 124, 101, .24); }
    }
    """#
}

extension WebDocumentContainerViewController {
    var helpHost: NSView { webView ?? view }

    private func runHelp(_ script: String, _ arguments: [String: Any] = [:], done: ((Any?) -> Void)? = nil) {
        guard spineLoaded, let webView else { return }
        webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
            guard let done else { return }
            let value = try? result.get()
            DispatchQueue.main.async { done(value) }
        }
    }

    func beginHelp(_ selection: SelectionContext, onMove: @escaping (HelpPlace?) -> Void) {
        onHelpMove = onMove
        runHelp("return window.readerHelpBegin(quote);", ["quote": selection.text])
    }

    func makeHelpRoom() { runHelp("window.readerHelpRoom(lane);", ["lane": Double(HelpCardController.lane)]) }
    func releaseHelpRoom() { runHelp("window.readerHelpRoom(0);") }

    func markHelp(_ quotes: [String], numbered: Bool) {
        runHelp("window.readerHelpMark(quotes, numbered);", ["quotes": quotes, "numbered": numbered])
    }

    func lightHelp(_ index: Int?) {
        runHelp("window.readerHelpLight(at);", ["at": index.map { $0 as Any } ?? NSNull()])
    }

    func endHelp() {
        onHelpMove = nil
        runHelp("window.readerHelpEnd();")
    }

    func selectParagraph() { runHelp("window.readerSelectParagraph();") }

    func glowNote(_ id: String) { runHelp("getSelection().removeAllRanges(); window.readerRevealTarget({id});", ["id": id]) }
}
