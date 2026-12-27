#if READER_E2E
import AppKit
import Foundation
import PDFKit
import ReaderCore
import WebKit

/// Implements `openBook`, `selectQuote`, and safe read-only `web` DOM queries (spec §7.5.2).
/// Arbitrary JavaScript evaluation is deliberately forbidden; only named read-only queries
/// and data-parameterized selectors are accepted.
enum E2EWebAndSelection {
    static var lastOpenError: String?

    // MARK: - openBook

    static func openBook(
        path: String,
        completion: @escaping (Result<E2EOpenBookResult, Error>) -> Void
    ) {
        guard !path.isEmpty else {
            completion(.failure(E2EDriverCommandError(code: "invalid_params", message: "openBook requires a non-empty 'path'")))
            return
        }
        guard FileManager.default.fileExists(atPath: path) else {
            completion(.failure(E2EDriverCommandError(code: "not_found", message: "Book path does not exist: \(path)")))
            return
        }
        let url = URL(fileURLWithPath: path)
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
            if let error {
                let message = error.localizedDescription
                Self.lastOpenError = message
                completion(.success(E2EOpenBookResult(opened: false, path: path, error: message)))
                return
            }
            Self.lastOpenError = nil
            if let window = document?.windowControllers.first?.window {
                window.makeKeyAndOrderFront(nil)
            }
            completion(.success(E2EOpenBookResult(opened: true, path: path, error: nil)))
        }
    }

    // MARK: - selectQuote

    static func selectQuote(
        quote: String,
        prefix: String?,
        suffix: String?,
        occurrence: Int?,
        completion: @escaping (Result<E2ESelectQuoteResult, Error>) -> Void
    ) {
        let needle = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else {
            completion(.failure(E2EDriverCommandError(code: "invalid_params", message: "selectQuote requires a non-empty 'quote'")))
            return
        }
        guard let controller = activeReaderController(windowName: nil) else {
            completion(.failure(E2EDriverCommandError(code: "no_document", message: "No open Reader document window")))
            return
        }

        if let pdfController = controller.pdfController {
            let result = selectQuoteInPDF(
                pdfController: pdfController,
                quote: needle,
                prefix: prefix,
                suffix: suffix,
                occurrence: occurrence
            )
            completion(.success(result))
            return
        }

        if let webController = controller.webController {
            selectQuoteInWeb(
                webController: webController,
                quote: needle,
                prefix: prefix,
                suffix: suffix,
                occurrence: occurrence,
                completion: completion
            )
            return
        }

        completion(.failure(E2EDriverCommandError(code: "no_surface", message: "Active window has neither a PDF nor Web reading pane")))
    }

    private static func selectQuoteInPDF(
        pdfController: PDFContainerViewController,
        quote: String,
        prefix: String?,
        suffix: String?,
        occurrence: Int?
    ) -> E2ESelectQuoteResult {
        let pdfView = pdfController.pdfView
        guard let document = pdfView.document else {
            return E2ESelectQuoteResult(selected: false, matchedText: nil, page: nil)
        }

        struct Candidate {
            var selection: PDFSelection
            var pageNumber: Int
            var score: Int
            var order: Int
        }

        var candidates: [Candidate] = []
        let normPrefix = normalizeSpaces(prefix ?? "")
        let normSuffix = normalizeSpaces(suffix ?? "")

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex), let pageText = page.string, !pageText.isEmpty else {
                continue
            }
            var searchStart = pageText.startIndex
            while searchStart < pageText.endIndex,
                  let range = pageText.range(of: quote, options: [], range: searchStart..<pageText.endIndex) {
                if let sel = page.selection(for: NSRange(range, in: pageText)) {
                    let score = contextScore(
                        in: pageText,
                        range: range,
                        prefix: normPrefix,
                        suffix: normSuffix
                    )
                    candidates.append(Candidate(
                        selection: sel,
                        pageNumber: pageIndex + 1,
                        score: score,
                        order: candidates.count
                    ))
                }
                searchStart = range.upperBound
            }
        }

        // A quote that runs over a line break has no exact match in the page's text.
        if candidates.isEmpty {
            for pageIndex in 0..<document.pageCount {
                guard let page = document.page(at: pageIndex), let range = LooseText.range(of: quote, in: page.string ?? ""),
                      let selection = page.selection(for: range) else { continue }
                candidates.append(Candidate(selection: selection, pageNumber: pageIndex + 1, score: 0, order: candidates.count))
            }
        }

        // Fallback to PDFDocument.findString for quotes spanning line breaks or ligatures.
        if candidates.isEmpty {
            let found = document.findString(quote, withOptions: .caseInsensitive)
            for (idx, sel) in found.enumerated() {
                let pageNum = sel.pages.first.map { document.index(for: $0) + 1 } ?? 1
                candidates.append(Candidate(selection: sel, pageNumber: pageNum, score: 0, order: idx))
            }
        }

        guard !candidates.isEmpty else {
            return E2ESelectQuoteResult(selected: false, matchedText: nil, page: nil)
        }

        if !normPrefix.isEmpty || !normSuffix.isEmpty {
            candidates.sort { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.order < rhs.order
            }
        }

        let targetIndex = occurrence.map { $0 >= 1 ? $0 - 1 : 0 } ?? 0
        guard candidates.indices.contains(targetIndex) else {
            return E2ESelectQuoteResult(selected: false, matchedText: nil, page: nil)
        }

        let chosen = candidates[targetIndex]
        pdfView.go(to: chosen.selection)
        pdfView.setCurrentSelection(chosen.selection, animate: false)
        pdfController.captureSelection(showBar: true)
        return E2ESelectQuoteResult(
            selected: true,
            matchedText: chosen.selection.string ?? quote,
            page: chosen.pageNumber
        )
    }

    private static func selectQuoteInWeb(
        webController: WebDocumentContainerViewController,
        quote: String,
        prefix: String?,
        suffix: String?,
        occurrence: Int?,
        completion: @escaping (Result<E2ESelectQuoteResult, Error>) -> Void
    ) {
        guard let webView = webController.webView, webController.spineLoaded else {
            completion(.success(E2ESelectQuoteResult(selected: false, matchedText: nil, page: nil)))
            return
        }

        let targetIdx = occurrence.map { $0 >= 1 ? $0 - 1 : 0 } ?? 0
        let args: [String: Any] = [
            "quote": quote,
            "prefix": prefix ?? "",
            "suffix": suffix ?? "",
            "occurrenceIndex": targetIdx,
        ]

        webView.callAsyncJavaScript(Self.webSelectQuoteBody, arguments: args, in: nil, in: .page) { result in
            DispatchQueue.main.async {
                switch result {
                case .failure(let error):
                    completion(.failure(E2EDriverCommandError(code: "web_error", message: error.localizedDescription)))
                case .success(let value):
                    guard let dict = value as? [String: Any],
                          (dict["selected"] as? Bool) == true else {
                        completion(.success(E2ESelectQuoteResult(selected: false, matchedText: nil, page: nil)))
                        return
                    }
                    let matched = dict["matchedText"] as? String ?? quote
                    let sectionIdx = (dict["sectionIndex"] as? NSNumber)?.intValue
                    let page = sectionIdx.map { $0 + 1 } ?? webController.session.page
                    completion(.success(E2ESelectQuoteResult(selected: true, matchedText: matched, page: page)))
                }
            }
        }
    }

    // MARK: - web (Safe Read-Only Queries)

    static func webQuery(
        script: String,
        windowName: String?,
        completion: @escaping (Result<E2EWebQueryResult, Error>) -> Void
    ) {
        guard let controller = activeReaderController(windowName: windowName),
              let webController = controller.webController,
              let webView = webController.webView,
              webController.spineLoaded else {
            completion(.failure(E2EDriverCommandError(code: "no_webview", message: "No loaded WebKit reading view in target window")))
            return
        }

        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Named highlight count & FlowRunner's exact `web: { highlights: N }` query.
        if trimmed == "countHighlights"
            || trimmed == "highlightElementCount"
            || trimmed == "document.querySelectorAll('[data-reader-highlight], .reader-highlight, mark.reader-highlight').length" {
            runFixedWebQuery(webView: webView, body: Self.countHighlightsBody, arguments: [:], completion: completion)
            return
        }

        if trimmed == "rawHighlightElementCount" {
            runFixedWebQuery(
                webView: webView,
                body: "return document.querySelectorAll(\"span[class^='reader-hl-']\").length;",
                arguments: [:],
                completion: completion
            )
            return
        }

        if trimmed == "domNodeCount" {
            runFixedWebQuery(
                webView: webView,
                body: "return document.querySelectorAll('*').length;",
                arguments: [:],
                completion: completion
            )
            return
        }

        if trimmed == "marginNoteCount" {
            runFixedWebQuery(
                webView: webView,
                body: "return document.querySelectorAll('.reader-glyph').length;",
                arguments: [:],
                completion: completion
            )
            return
        }

        if trimmed == "selectionText" {
            runFixedWebQuery(
                webView: webView,
                body: "return String(window.getSelection ? window.getSelection() : '');",
                arguments: [:],
                completion: completion
            )
            return
        }

        if trimmed == "title" {
            runFixedWebQuery(webView: webView, body: "return document.title || '';", arguments: [:], completion: completion)
            return
        }

        // 2. Body text query & FlowRunner's exact `web: { text: /regex/ }` query.
        if trimmed == "bodyText" || trimmed == "document.body ? document.body.innerText : ''" {
            runFixedWebQuery(
                webView: webView,
                body: "return document.body ? document.body.innerText : '';",
                arguments: [:],
                completion: completion
            )
            return
        }

        // 3. Named parameterized queries: textContains:<needle>, findMatchCount:<needle>, selector:<css>.
        if trimmed.hasPrefix("textContains:") {
            let needle = String(trimmed.dropFirst("textContains:".count))
            runFixedWebQuery(
                webView: webView,
                body: "return (document.body ? document.body.innerText : '').includes(needle);",
                arguments: ["needle": needle],
                completion: completion
            )
            return
        }

        if trimmed == "findMatchCount" || trimmed.hasPrefix("findMatchCount:") {
            let query = trimmed.hasPrefix("findMatchCount:")
                ? String(trimmed.dropFirst("findMatchCount:".count))
                : webController.session.findQuery
            runFixedWebQuery(
                webView: webView,
                body: Self.findMatchCountBody,
                arguments: ["query": query],
                completion: completion
            )
            return
        }

        if let cssSelector = extractQuerySelectorAllLength(trimmed) {
            runFixedWebQuery(
                webView: webView,
                body: "return document.querySelectorAll(sel).length;",
                arguments: ["sel": cssSelector],
                completion: completion
            )
            return
        }

        completion(.failure(E2EDriverCommandError(
            code: "unsupported_web_query",
            message: "Refusing arbitrary script evaluation. Unsupported read-only web query: '\(trimmed)'"
        )))
    }

    // MARK: - Helpers

    static func activeReaderController(windowName: String?) -> ReaderWindowController? {
        if let win = E2EInputActions.resolveWindow(named: windowName),
           let ctrl = win.windowController as? ReaderWindowController {
            return ctrl
        }
        for win in E2ETreeWalker.shared.collectVisibleWindows() {
            if let ctrl = win.windowController as? ReaderWindowController {
                return ctrl
            }
        }
        return nil
    }

    private static func runFixedWebQuery(
        webView: WKWebView,
        body: String,
        arguments: [String: Any],
        completion: @escaping (Result<E2EWebQueryResult, Error>) -> Void
    ) {
        webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let raw):
                    completion(.success(E2EWebQueryResult(value: E2EWireJSON.fromAny(raw))))
                case .failure(let error):
                    completion(.failure(E2EDriverCommandError(code: "web_error", message: error.localizedDescription)))
                }
            }
        }
    }

    /// Extracts `<css>` from FlowRunner's `document.querySelectorAll('<css>').length` pattern
    /// or `selector:<css>` so `<css>` is passed strictly as a data argument to `querySelectorAll`.
    private static func extractQuerySelectorAllLength(_ input: String) -> String? {
        if input.hasPrefix("selector:") {
            let sel = String(input.dropFirst("selector:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return sel.isEmpty ? nil : sel
        }
        let prefix = "document.querySelectorAll('"
        let suffix = "').length"
        guard input.hasPrefix(prefix), input.hasSuffix(suffix) else { return nil }
        let inner = String(input.dropFirst(prefix.count).dropLast(suffix.count))
        let unescaped = inner
            .replacingOccurrences(of: "\\'", with: "'")
            .replacingOccurrences(of: "\\\\", with: "\\")
        return unescaped.isEmpty ? nil : unescaped
    }

    private static func normalizeSpaces(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func contextScore(
        in pageText: String,
        range: Range<String.Index>,
        prefix: String,
        suffix: String
    ) -> Int {
        var score = 0
        if !prefix.isEmpty {
            let start = pageText.index(range.lowerBound, offsetBy: -min(prefix.count + 24, pageText.distance(from: pageText.startIndex, to: range.lowerBound)), limitedBy: pageText.startIndex) ?? pageText.startIndex
            let before = normalizeSpaces(String(pageText[start..<range.lowerBound]))
            if before.hasSuffix(prefix) { score += prefix.count * 2 }
            else if before.contains(prefix) { score += prefix.count }
        }
        if !suffix.isEmpty {
            let end = pageText.index(range.upperBound, offsetBy: min(suffix.count + 24, pageText.distance(from: range.upperBound, to: pageText.endIndex)), limitedBy: pageText.endIndex) ?? pageText.endIndex
            let after = normalizeSpaces(String(pageText[range.upperBound..<end]))
            if after.hasPrefix(suffix) { score += suffix.count * 2 }
            else if after.contains(suffix) { score += suffix.count }
        }
        return score
    }

    // MARK: - Fixed Safe JS Bodies

    private static let countHighlightsBody = #"""
    const spans = document.querySelectorAll("span[class^='reader-hl-']:not(.reader-hl-note, .reader-hl-dot, .reader-hl-word), [data-reader-highlight], .reader-highlight, mark.reader-highlight");
    const ids = new Set();
    let anonymous = 0;
    for (const el of spans) {
      const id = el.dataset && (el.dataset.annotationId || el.dataset.readerHighlight);
      if (id) { ids.add(id); } else { anonymous += 1; }
    }
    return ids.size + anonymous;
    """#

    private static let findMatchCountBody = #"""
    const needle = String(query || "").trim().toLowerCase();
    if (!needle || !document.body) return 0;
    const text = (document.body.innerText || "").toLowerCase();
    let count = 0;
    let pos = 0;
    while ((pos = text.indexOf(needle, pos)) >= 0) {
      count += 1;
      pos += needle.length;
    }
    return count;
    """#

    private static let webSelectQuoteBody = #"""
    const SKIP = "script, style, noscript, template, .reader-glyph, .reader-note-pill, .reader-copy, [data-tts-exclude=\"true\"]";
    const BLOCKS = new Set(["address","article","aside","blockquote","body","caption","dd","details","div","dl","dt","figcaption","figure","footer","h1","h2","h3","h4","h5","h6","header","hr","li","main","nav","ol","p","pre","section","summary","table","tbody","td","tfoot","th","thead","tr","ul"]);
    const normalize = s => String(s || "").replace(/\s+/g, " ").trim();
    const needle = normalize(quote);
    if (!needle || !document.body) return { selected: false };

    let text = "", gap = false;
    const nodes = [], runs = [];
    (function walk(root) {
      for (let child = root.firstChild; child; child = child.nextSibling) {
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
    })(document.body);

    const pointAt = pos => {
      let lo = 0, hi = runs.length - 1;
      while (lo < hi) {
        const mid = (lo + hi + 1) >> 1;
        if (runs[mid].at <= pos) lo = mid; else hi = mid - 1;
      }
      const run = runs[lo];
      return { node: nodes[run.node], offset: run.offset + pos - run.at };
    };

    const hits = [];
    for (let at = text.indexOf(needle); at >= 0; at = text.indexOf(needle, at + 1)) {
      hits.push({ at, end: at + needle.length, order: hits.length });
    }
    if (!hits.length) return { selected: false };

    const normPre = normalize(prefix);
    const normSuf = normalize(suffix);
    if (hits.length > 1 && (normPre || normSuf)) {
      const commonSuffix = (a, b) => { let n = 0; while (n < a.length && n < b.length && a[a.length - 1 - n] === b[b.length - 1 - n]) n++; return n; };
      const commonPrefix = (a, b) => { let n = 0; while (n < a.length && n < b.length && a[n] === b[n]) n++; return n; };
      hits.sort((a, b) => {
        const score = h => {
          const before = text.slice(Math.max(0, h.at - normPre.length - 2), h.at).trimEnd();
          const after = text.slice(h.end, h.end + normSuf.length + 2).trimStart();
          return commonSuffix(before, normPre) + commonPrefix(after, normSuf);
        };
        return score(b) - score(a) || a.order - b.order;
      });
    }

    const idx = Math.max(0, Number(occurrenceIndex || 0));
    if (idx >= hits.length) return { selected: false };
    const hit = hits[idx];
    const startPt = pointAt(hit.at);
    const endPt = pointAt(hit.end - 1);
    const range = document.createRange();
    range.setStart(startPt.node, startPt.offset);
    range.setEnd(endPt.node, endPt.offset + 1);

    const holder = startPt.node.parentElement;
    if (holder && holder.scrollIntoView) {
      holder.scrollIntoView({ block: "center", behavior: "instant" });
    }
    const sel = window.getSelection();
    sel.removeAllRanges();
    sel.addRange(range);

    const payload = window.readerSelection ? window.readerSelection() : null;
    if (payload && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.reader) {
      window.webkit.messageHandlers.reader.postMessage(payload);
    }
    return {
      selected: true,
      matchedText: sel.toString() || needle,
      sectionIndex: payload ? payload.index : 0
    };
    """#
}
#endif
