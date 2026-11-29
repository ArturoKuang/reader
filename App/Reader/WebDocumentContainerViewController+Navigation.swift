import AppKit
import ReaderCore
import WebKit

extension WebDocumentContainerViewController: WKNavigationDelegate, WKScriptMessageHandler {
    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        spineLoaded = true
        if !didEmitFirstDrawn {
            didEmitFirstDrawn = true
            ReaderSignals.emit(
                ReaderSignals.pageFirstDrawn,
                object: self,
                document: session.bookURL.path,
                info: [
                    "kind": session.bookKind.rawValue,
                    "page": "\(session.page)",
                ]
            )
        }
        ReaderSignals.emit(
            ReaderSignals.annotationsPainted,
            object: self,
            document: session.bookURL.path,
            info: [
                "kind": session.bookKind.rawValue,
                "highlights": "\(session.highlights.count)",
                "notes": "\(session.notes.count)",
            ]
        )
        // Picks up anything chosen while the page was loading, before scrolling measures it.
        applyLiveStyle()
        resumeTTSAfterLoad()
        if let pending = session.pendingMarkReveal {
            session.pendingMarkReveal = nil
            pendingChapterScroll = pending.scrollY
            if let cfi = pending.cfi, let parsed = EPUBCFI(value: cfi), let spine = parsed.spineIndex {
                chapterIndex = spine
            } else if let page = pending.page {
                chapterIndex = max(page - 1, 0)
            }
        } else if session.pendingReaderLink != nil || session.pendingAnchor != nil {
            consumePendingJump()
        } else if pendingChapterScroll == nil {
            scrollToCurrentSection()
        }
        healthMonitor.didFinishNavigation()
        if pendingChapterScroll != nil, let epub = session.epub, epub.spine.indices.contains(chapterIndex) {
            scrollToSpine(epub.spine[chapterIndex].id)
        }
        let generation = healthMonitor.loadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self, weak webView] in
            guard let self, let webView, webView === self.webView,
                  generation == self.healthMonitor.loadGeneration, self.spineLoaded else { return }
            self.acceptSpineReports = true
            self.session.finishViewRestore()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        handleNavigationFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        handleNavigationFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        spineLoaded = false
        healthMonitor.recoverBlankWebView(reason: "process-terminated")
    }

    private func handleNavigationFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        spineLoaded = false
        healthMonitor.recoverBlankWebView(reason: "navigation-error:\(nsError.code)")
    }

    /// The web view only ever shows the loaded document; every link leaves through here.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        // loadHTMLString arrives as `.other`; same-document fragments scroll in place.
        let sameDocument = url.fragment != nil && url.path == webView.url?.path && url.scheme == webView.url?.scheme
        if sameDocument || (navigationAction.navigationType == .other && navigationAction.targetFrame?.isMainFrame != false) {
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        guard navigationAction.navigationType == .linkActivated else { return }
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto", "obsidian", "reader":
            NSWorkspace.shared.open(url)
        case "reader-wikilink":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            openWikiLink(target: items.first { $0.name == "target" }?.value ?? "", heading: items.first { $0.name == "heading" }?.value)
        case LocalAssetSchemeHandler.scheme:
            // A relative Markdown link, such as [next](chapter-2.md#setup).
            guard BookKind.from(path: url.path) != nil else { return session.showToast("Can't open \(url.lastPathComponent)") }
            openWikiLink(target: relativeTarget(url.path), heading: url.fragment)
        case "file":
            // An EPUB link to another chapter.
            if let index = session.epub?.spine.firstIndex(where: { url.path.hasSuffix("/" + $0.href) }) {
                userNavigatedDuringTTS()
                showSection(index: index)
            }
        default:
            break
        }
    }

    private func relativeTarget(_ path: String) -> String {
        path.hasPrefix(documentDirectory + "/") ? String(path.dropFirst(documentDirectory.count + 1)) : path
    }

    private func openWikiLink(target: String, heading: String?) {
        let resolution = MarkdownWikiLinkResolver.resolve(target: target, heading: heading, currentFilePath: session.bookURL.path, vaultRoot: session.vaultRoot, fs: AppEnvironment.current.fs)
        switch resolution {
        case .localHeading(let anchor):
            scrollToAnchor(anchor)
        case .file(let path, let anchor):
            NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { [weak self] document, _, error in
                guard let document = document as? ReaderDocument else {
                    self?.session.showToast(error?.localizedDescription ?? "Couldn't open \(target)")
                    return
                }
                guard let anchor else { return }
                document.session?.pendingAnchor = anchor
                (document.windowControllers.first as? ReaderWindowController)?.consumePendingJump()
            }
        case .notFound(let target):
            session.showToast("Couldn't find \(target)")
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let parsed = WebBridgeMessage.parse(body) else { return }
        switch parsed {
        case .ttsManualScroll:
            userNavigatedDuringTTS()
        case .dismissBar:
            (view.window?.windowController as? ReaderWindowController)?.dismissSelectionBar()
        case .copy(let code):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            session.showToast("Copied")
        case .openAnnotation(let id, let option):
            if option {
                (view.window?.windowController as? ReaderWindowController)?.openInPane(id: id)
                return
            }
            session.lastAnnotationHit = id
            session.openAnnotation(id)
        case .scroll(let scrollY, let index):
            if let scrollY { chapterScroll = scrollY }
            if let index { chapterIndex = index }
        case .contextHighlight(let id):
            webView?.contextHighlightID = id
        case .spine(let index):
            guard acceptSpineReports else { return }
            applySection(index)
        case .selection(let payload):
            if let index = payload.index { applySection(index) }
            session.selection = selectionContext(from: payload)
            if let webView, let cssRect = payload.rect {
                let rect = viewRect(from: cssRect, in: webView)
                lastSelectionRect = rect
                if session.settings.showSelectionBar {
                    (view.window?.windowController as? ReaderWindowController)?.showSelectionBar(relativeTo: rect, in: webView)
                }
            } else {
                lastSelectionRect = nil
            }
        }
    }

    // MARK: - Document Loading

    func loadDocument() {
        hasLoadedDocument = true
        let generation = healthMonitor.beginDocumentLoad()
        spineLoaded = false
        loadedLayout = pageLayout
        if session.isMarkdown { loadMarkdown(generation: generation) } else { loadSpine(generation: generation) }
    }

    private func markdownOptions() -> MarkdownRenderOptions {
        appearance.markdownOptions(
            documentDirectory: documentDirectory,
            vaultRoot: session.vaultRoot,
            fontScale: fontScale,
            twoPages: session.twoPages
        )
    }

    private func loadMarkdown(generation: Int) {
        guard let model = session.markdown, let webView else { return }
        acceptSpineReports = false
        let style = appearance
        let script = readerScript() + """

        window.readerStyle(null, null, \(session.twoPages), \(WebHTMLBuilder.javaScriptString(style.highlightCSS)));
        """
        let html = MarkdownHTMLRenderer.renderDocumentHTML(model, options: markdownOptions(), injectedScript: script, fs: AppEnvironment.current.fs)
        if isViewVisibleOnScreen {
            healthMonitor.scheduleLoadTimeout(generation: generation, delay: 6.0, allowProgressGrace: true)
        }
        webView.loadHTMLString(html, baseURL: LocalAssetSchemeHandler.url(for: session.bookURL))
    }

    /// Swaps only the article, so the page neither flashes nor loses its scroll position.
    func reloadMarkdown(_ data: Data) {
        session.reloadMarkdown(data: data)
        (view.window?.windowController?.document as? ReaderDocument)?.bookDidChange(data)
        // The spoken plan indexes the old text, so it cannot survive the swap.
        if ttsBottomInset > 0 { onTTSContentInvalidated?() }
        guard hasLoadedDocument else { return }
        guard spineLoaded, let model = session.markdown else { return loadDocument() }
        let article = MarkdownHTMLRenderer.renderArticleHTML(model, options: markdownOptions(), fs: AppEnvironment.current.fs)
        call("window.readerReplaceArticle(article, JSON.parse(highlights), JSON.parse(notes))", [
            "article": article, "highlights": highlightScript(), "notes": marginNoteScript(),
        ])
    }

    private func loadSpine(generation: Int) {
        guard let epub = session.epub, let webView else { return }
        // An inactive pane does not write the shared page, so a load the voice asked for names its own.
        let requested = ttsPendingScroll?.section ?? session.page - 1
        let target = min(max(requested, 0), max(epub.spine.count - 1, 0))
        displayedSpineIndex = target
        let items: [EPUBSpineItem]
        if session.continuous {
            items = epub.spine
            loadedSpineIndices = Set(epub.spine.indices)
        } else if session.twoPages {
            items = Array(epub.spine.dropFirst(target).prefix(2))
            loadedSpineIndices = Set(target..<(target + items.count))
        } else {
            items = [epub.spine[target]]
            loadedSpineIndices = [target]
            if publishesPosition {
                session.sectionTitle = epub.spine[target].title
                session.updatePage(target + 1, count: epub.spine.count, section: epub.spine[target].title)
            }
        }
        acceptSpineReports = false
        applySection(target)
        let html = WebHTMLBuilder.epubDocumentHTML(
            items: items,
            in: epub,
            placements: cachedSpinePlacements,
            appearance: appearance,
            fontScale: fontScale,
            twoPages: session.twoPages,
            continuous: session.continuous,
            annotationCSS: WebAnnotationScript.css,
            script: readerScript()
        )
        if isViewVisibleOnScreen {
            healthMonitor.scheduleLoadTimeout(generation: generation, delay: 6.0, allowProgressGrace: true)
        }
        webView.loadHTMLString(html, baseURL: session.epubRoot)
    }

    private func readerScript() -> String {
        WebDocumentScript.source(
            highlightsJSON: highlightScript(),
            marginNotesJSON: marginNoteScript(),
            theme: session.package.state.epubTheme
        )
    }

    // MARK: - Section Navigation

    func reveal(_ position: ReadingPosition) {
        userNavigatedDuringTTS()
        if session.isMarkdown, let anchor = position.cfi.flatMap({ MarkdownAnchor(value: $0) }) {
            applySection(anchor.sectionIndex)
            scrollToAnchor(anchor.anchorID)
            if let quote = position.quote, !quote.isEmpty { flash(quote) }
            return
        }
        let index: Int
        if let cfi = position.cfi, let parsed = EPUBCFI(value: cfi), let spine = parsed.spineIndex {
            index = spine
        } else if let page = position.page {
            index = page - 1
        } else {
            return
        }
        pendingChapterScroll = position.scrollY
        showSection(index: index)
        if let quote = position.quote, !quote.isEmpty { flash(quote) }
    }

    func showInPane(_ position: ReadingPosition) {
        reveal(position)
    }

    func publishCurrentPosition() {
        guard publishesPosition else { return }
        applySection(displayedSpineIndex)
    }

    func consumePendingJump() {
        guard spineLoaded else { return }
        if session.pendingAnchor != nil || session.pendingReaderLink != nil { userNavigatedDuringTTS() }
        if let anchor = session.pendingAnchor {
            session.pendingAnchor = nil
            scrollToAnchor(anchor)
        }
        guard let link = session.pendingReaderLink else { return }
        session.pendingReaderLink = nil
        let quote = session.highlights.first { $0.id == link.id }?.quote ?? session.notes.first { $0.id == link.id }?.quote ?? ""
        if let location = link.location, let anchor = MarkdownAnchor(value: location) {
            reveal(ReadingPosition(cfi: anchor.rawValue))
        } else if let location = link.location, let cfi = EPUBCFI(value: location), let index = cfi.spineIndex {
            showSection(index: index)
        } else {
            scrollToCurrentSection()
        }
        if !quote.isEmpty { flash(quote) }
    }

    func scrollToAnchor(_ anchor: String) {
        call("window.readerScrollToAnchor(anchor)", ["anchor": anchor])
    }

    func call(_ body: String, _ arguments: [String: Any]) {
        webView?.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page, completionHandler: nil)
    }

    func currentPosition() -> ReadingPosition {
        ReadingPosition(
            page: chapterIndex + 1,
            scrollY: chapterScroll,
            zoom: fontScale,
            cfi: session.currentLocation(),
            section: session.sectionTitle,
            quote: session.selection?.text
        )
    }

    func showSection(index: Int) {
        guard index >= 0, index < session.pageCount else { return }
        applySection(index)
        guard hasLoadedDocument else { return }
        if let markdown = session.markdown {
            guard markdown.sections.indices.contains(index) else { return }
            scrollToAnchor(markdown.sections[index].anchorID)
        } else if let epub = session.epub, epub.spine.indices.contains(index) {
            if session.continuous && spineLoaded {
                scrollToSpine(epub.spine[index].id)
            } else {
                loadDocument()
            }
        }
    }

    func scrollToCurrentSection() {
        guard session.isMarkdown || session.continuous else { return }
        let index = min(max(session.page - 1, 0), max(session.pageCount - 1, 0))
        // The top of a Markdown file includes its properties, so section one stays put.
        if session.isMarkdown && index == 0 { return applySection(0) }
        showSection(index: index)
    }

    func scrollToSpine(_ id: String) {
        acceptSpineReports = false
        let escaped = id.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        if let fraction = pendingChapterScroll {
            pendingChapterScroll = nil
            let script = """
            (function() {
              const el = document.getElementById('spine-\(escaped)');
              const y = el ? el.offsetTop + el.offsetHeight * \(fraction) : document.body.scrollHeight * \(fraction);
              window.scrollTo(0, y);
            })();
            """
            webView?.evaluateJavaScript(script)
        } else {
            webView?.evaluateJavaScript("document.getElementById('spine-\(escaped)')?.scrollIntoView({block:'start'})")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.acceptSpineReports = true
        }
    }

    func applySection(_ index: Int) {
        let count: Int
        let title: String
        if let markdown = session.markdown {
            guard markdown.sections.indices.contains(index) else { return }
            count = markdown.sections.count
            title = markdown.sections[index].title
        } else if let epub = session.epub, epub.spine.indices.contains(index) {
            let placement = cachedSpinePlacements.indices.contains(index) ? cachedSpinePlacements[index] : SpinePlacement(title: epub.spine[index].title, chapter: nil)
            count = epub.spine.count
            title = placement.title.isEmpty ? epub.spine[index].title : placement.title
        } else {
            return
        }
        displayedSpineIndex = index
        chapterIndex = index
        refreshPaneTitle()
        guard publishesPosition else { return }
        session.updatePage(index + 1, count: count, section: title)
    }

    private func flash(_ quote: String) {
        let literal = WebHTMLBuilder.javaScriptString(quote)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.webView?.evaluateJavaScript("window.readerFlash && window.readerFlash(\(literal))")
        }
    }
}
