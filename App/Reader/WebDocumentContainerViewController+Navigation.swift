import AppKit
import ReaderCore
import WebKit

extension WebDocumentContainerViewController: WKNavigationDelegate, WKScriptMessageHandler {
    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        if session.bookKind == .html { return indexHTML(in: webView) }
        finishDocumentLoad(webView)
    }

    func finishDocumentLoad(_ webView: WKWebView) {
        spineLoaded = true
        if !didEmitFirstDrawn {
            didEmitFirstDrawn = true
            let page = "\(session.page)"
            ReaderSignals.emit(
                ReaderSignals.pageFirstDrawn,
                object: self,
                document: session.bookURL.path,
                info: [
                    "kind": session.bookKind.rawValue,
                    "page": page,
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
        // A jump the reader asked for outranks following the voice.
        if session.pendingMarkReveal != nil || session.pendingReaderLink != nil || session.pendingAnchor != nil || pendingReveal != nil {
            userNavigatedDuringTTS()
        }
        let voiceOwnsView = resumeTTSAfterLoad()
        guardTTSProgrammaticScroll()
        let opening = !didRestoreOpeningPosition && publishesPosition ? session.openingPosition : nil
        didRestoreOpeningPosition = true
        if let queuedReveal = pendingReveal {
            pendingReveal = nil
            reveal(queuedReveal)
        } else if let pending = session.pendingMarkReveal {
            session.pendingMarkReveal = nil
            let fraction = pending.scrollY ?? 0
            pendingChapterScroll = nil
            if let cfi = pending.cfi, let parsed = EPUBCFI(value: cfi), let spine = parsed.spineIndex {
                chapterIndex = spine
            } else if let page = pending.page {
                chapterIndex = max(page - 1, 0)
            }
            chapterScroll = fraction
            applySection(chapterIndex)
            restoreWebScroll(sectionIndex: chapterIndex, fraction: fraction)
        } else if session.pendingReaderLink != nil || session.pendingAnchor != nil {
            consumePendingJump()
        } else if !voiceOwnsView {
            if let fraction = pendingChapterScroll {
                pendingChapterScroll = nil
                chapterScroll = fraction
                restoreWebScroll(sectionIndex: chapterIndex, fraction: fraction)
            } else if let opening {
                let targetIndex = min(max((opening.page ?? session.page) - 1, 0), max(session.pageCount - 1, 0))
                chapterIndex = targetIndex
                chapterScroll = opening.scrollY ?? 0
                applySection(targetIndex)
                restoreWebScroll(sectionIndex: targetIndex, fraction: chapterScroll)
                // Another device left off at this line.
                if opening.quote != nil { revealWebTarget(opening, sectionIndex: targetIndex, anchorID: nil) }
            } else {
                scrollToCurrentSection()
            }
        }
        healthMonitor.didFinishNavigation()
        if let fragment = pendingFragment {
            pendingFragment = nil
            if loadedSpineIndices.contains(fragment.index) { scrollToFragment(fragment.id, inSpine: fragment.index) }
        }
        let generation = healthMonitor.loadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self, weak webView] in
            guard let self, let webView, webView === self.webView,
                  generation == self.healthMonitor.loadGeneration, self.spineLoaded else { return }
            self.acceptSpineReports = true
            self.session.finishViewRestore()
            self.webView?.evaluateJavaScript("window.readerReportLine && readerReportLine()")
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
        let isHTML = session.bookKind == .html
        let sameDocument = url.fragment != nil && url.path == webView.url?.path && url.scheme == webView.url?.scheme && url.host == webView.url?.host
        let initialLoad = navigationAction.navigationType == .other && navigationAction.targetFrame?.isMainFrame != false
        if isHTML, sameDocument, let fragment = url.fragment {
            decisionHandler(.cancel)
            if navigationAction.navigationType == .linkActivated { rememberPlaceBeforeLink() }
            scrollToAnchor(fragment.removingPercentEncoding ?? fragment)
            return
        }
        if sameDocument || (initialLoad && (!isHTML || url == LocalAssetSchemeHandler.url(for: session.bookURL) || url.absoluteString == "about:blank")) {
            if sameDocument, navigationAction.navigationType == .linkActivated { rememberPlaceBeforeLink() }
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        guard navigationAction.navigationType == .linkActivated else { return }
        let scheme = url.scheme?.lowercased()
        if isHTML, !["http", "https", "mailto", LocalAssetSchemeHandler.scheme].contains(scheme ?? "") { return }
        switch scheme {
        case "http", "https", "mailto", "obsidian", "reader":
            NSWorkspace.shared.open(url)
        case "reader-wikilink":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            openWikiLink(target: items.first { $0.name == "target" }?.value ?? "", heading: items.first { $0.name == "heading" }?.value)
        case LocalAssetSchemeHandler.scheme:
            // A relative link in a Markdown or HTML document.
            guard BookKind.from(path: url.path) != nil else { return session.showToast("Can't open \(url.lastPathComponent)") }
            openWikiLink(target: relativeTarget(url.path), heading: url.fragment)
        case "file":
            // An EPUB link to a chapter, possibly the one on screen.
            if let index = spineIndex(linkedBy: url) {
                rememberPlaceBeforeLink()
                followSpineLink(to: index, fragment: url.fragment)
            }
        default:
            break
        }
    }

    private func rememberPlaceBeforeLink() {
        let here = currentPosition()
        session.recordJump(from: here, to: here)
    }

    /// Links resolve against the extraction root rather than the chapter's folder, so match on
    /// the longest run of trailing path components. Ties go to the chapter nearest the one shown.
    private func spineIndex(linkedBy url: URL) -> Int? {
        guard let epub = session.epub else { return nil }
        let target = Array(url.standardizedFileURL.pathComponents.reversed())
        let matches = epub.spine.enumerated().compactMap { index, item -> (index: Int, shared: Int)? in
            let href = item.href.removingPercentEncoding ?? item.href
            let parts = Paths.normalize(href).split(separator: "/").map(String.init).reversed()
            let shared = zip(parts, target).prefix { $0 == $1 }.count
            return shared > 0 ? (index, shared) : nil
        }
        return matches.max { a, b in
            (a.shared, -abs(a.index - displayedSpineIndex)) < (b.shared, -abs(b.index - displayedSpineIndex))
        }?.index
    }

    private func followSpineLink(to index: Int, fragment: String?) {
        userNavigatedDuringTTS()
        let id = fragment.map { $0.removingPercentEncoding ?? $0 } ?? ""
        if spineLoaded, loadedSpineIndices.contains(index) {
            applySection(index)
            scrollToFragment(id, inSpine: index)
        } else {
            pendingFragment = id.isEmpty ? nil : (index, id)
            showSection(index: index)
        }
    }

    /// Ids repeat across chapters, so look inside the linked one. No fragment means its start.
    private func scrollToFragment(_ id: String, inSpine index: Int) {
        call("""
        const section = document.querySelector('section[data-index="' + index + '"]');
        if (!section) return;
        const name = CSS.escape(id);
        const target = (id && section.querySelector('[id="' + name + '"], a[name="' + name + '"]')) || section;
        for (let el = target; el; el = el.parentElement) if (el.tagName.toLowerCase() === "details") el.open = true;
        target.scrollIntoView({block: "start"});
        """, ["index": index, "id": id])
    }

    private func relativeTarget(_ path: String) -> String {
        path.hasPrefix(documentDirectory + "/") ? String(path.dropFirst(documentDirectory.count + 1)) : path
    }

    private func openWikiLink(target: String, heading: String?) {
        let resolution = MarkdownWikiLinkResolver.resolve(target: target, heading: heading, currentFilePath: session.bookURL.path, vaultRoot: session.vaultRoot, fs: AppEnvironment.current.fs)
        switch resolution {
        case .localHeading(let anchor):
            scrollToAnchor(anchor)
        case .file(let path, let resolvedAnchor):
            // HTML fragment identifiers are case-sensitive, unlike Markdown slugs.
            let anchor = BookKind.from(path: path) == .html ? heading?.removingPercentEncoding : resolvedAnchor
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
        case .ttsContentStale:
            if ttsBottomInset > 0 { onTTSContentInvalidated?() }
        case .ttsClickSeek(let hit):
            seekReadAloud(toClick: hit)
        case .selectionCleared:
            session.selection = nil
        case .helpPlace(let line, let passage, let edge):
            guard let webView, message.webView === webView, let onHelpMove else { return }
            guard let line, let passage else { return onHelpMove(nil) }
            onHelpMove(HelpPlace(line: viewRect(from: line, in: webView), passage: viewRect(from: passage, in: webView), edge: CGFloat(edge)))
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
            if noteEditor?.toggleOff(id: id, in: noteHostView) == true { return }
            session.openAnnotation(id)
        case .noteAnchor(let id, let rect, let marginX):
            guard let webView, message.webView === webView,
                  let noteEditor, noteEditor.activeID(in: webView) == id else { return }
            noteEditor.updateAnchor(rect.map { viewRect(from: $0, in: webView) }, in: webView, bottomInset: ttsBottomInset, marginX: marginX)
        case .trace(let id, let rect):
            guard let webView, message.webView === webView else { return }
            openTrace(id, at: rect, in: webView)
        case .openImage(let payload):
            let allowedRoots = [documentDirectory] + (session.vaultRoot.map { [$0] } ?? []) + (session.epubRoot.map { [$0.path] } ?? [])
            if let content = ImageLightboxLoader.load(from: payload, allowedRoots: allowedRoots) {
                (view.window?.windowController as? ReaderWindowController)?.presentImageLightbox(content)
            }
        case .scroll(let scrollY, let index):
            guard acceptSpineReports else { return }
            if let scrollY { chapterScroll = scrollY }
            if let index {
                if index != displayedSpineIndex {
                    applySection(index)
                } else {
                    chapterIndex = index
                }
            }
            if publishesPosition, !session.viewRestorePending {
                session.rememberScroll(ReadingPosition(page: chapterIndex + 1, scrollY: chapterScroll))
            }
        case .line(let text, let offset):
            guard publishesPosition else { return }
            session.lastLine = ReadingLine.at(offset, in: text)
        case .contextHighlight(let id):
            webView?.contextHighlightID = id
        case .spine(let index):
            guard acceptSpineReports else { return }
            if index != displayedSpineIndex {
                applySection(index)
            }
        case .selection(let payload):
            if let index = payload.index { applySection(index) }
            session.selection = selectionContext(from: payload)
            (view.window?.windowController as? ReaderWindowController)?.offerHelp(in: self)
        }
    }

    // MARK: - Document Loading

    func loadDocument() {
        noteEditor?.closeIfShown()
        closeHelp()
        hasLoadedDocument = true
        let generation = healthMonitor.beginDocumentLoad()
        spineLoaded = false
        loadedLayout = pageLayout
        switch session.bookKind {
        case .html: loadHTML(generation: generation, readerScript: readerScript())
        case .markdown: loadMarkdown(generation: generation)
        case .epub: loadSpine(generation: generation)
        case .pdf: break
        }
    }

    private func markdownOptions() -> MarkdownRenderOptions {
        var options = appearance.markdownOptions(
            documentDirectory: documentDirectory,
            vaultRoot: session.vaultRoot,
            fontScale: fontScale,
            twoPages: session.twoPages
        )
        if appearance.fontCSS.isEmpty { options.fontFamily = "Iowan" }
        return options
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
        call("window.readerReplaceArticle(article, JSON.parse(highlights), JSON.parse(notes), showMarginNotes)", [
            "article": article, "highlights": highlightScript(), "notes": marginNoteScript(),
            "showMarginNotes": session.showMarginNotes,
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
            annotationCSS: WebAnnotationScript.css + "\n" + WebHelpScript.css,
            script: readerScript(),
            epubRootPath: session.epubRoot?.path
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
            showMarginNotes: session.showMarginNotes,
            echoesJSON: echoScript(),
            theme: session.package.state.epubTheme,
            computedVisibility: pageLayout == .wholeDocument
        )
    }

    // MARK: - Section Navigation

    func reveal(_ position: ReadingPosition) {
        session.finishViewRestoreNow()
        userNavigatedDuringTTS()
        if session.isArticle {
            guard spineLoaded else {
                pendingReveal = position
                return
            }
            let anchor = position.cfi.flatMap { MarkdownAnchor(value: $0) }
            let sectionIndex = anchor?.sectionIndex ?? position.page.map { max($0 - 1, 0) }
            let hasTarget = (position.annotationID?.isEmpty == false)
                || !(position.quote?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if let scrollY = position.scrollY, let index = sectionIndex {
                chapterScroll = scrollY
                applySection(index)
                restoreWebScroll(sectionIndex: index, fraction: scrollY)
                if publishesPosition {
                    session.rememberScroll(ReadingPosition(page: index + 1, scrollY: chapterScroll))
                }
                if hasTarget {
                    revealWebTarget(position, sectionIndex: index, anchorID: anchor?.anchorID)
                }
                return
            }
            if hasTarget {
                if let index = sectionIndex { applySection(index) }
                revealWebTarget(position, sectionIndex: sectionIndex, anchorID: anchor?.anchorID)
                return
            }
            if let anchor {
                applySection(anchor.sectionIndex)
                scrollToAnchor(anchor.anchorID)
                return
            }
            if let page = position.page {
                showSection(index: page - 1)
            }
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
        let hasTarget = (position.annotationID?.isEmpty == false)
            || !(position.quote?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if spineLoaded, loadedSpineIndices.contains(index) {
            if let scrollY = position.scrollY {
                chapterScroll = scrollY
                applySection(index)
                restoreWebScroll(sectionIndex: index, fraction: scrollY)
                if publishesPosition {
                    session.rememberScroll(ReadingPosition(page: index + 1, scrollY: chapterScroll))
                }
                if hasTarget {
                    revealWebTarget(position, sectionIndex: index, anchorID: nil)
                }
                return
            }
            if hasTarget {
                applySection(index)
                revealWebTarget(position, sectionIndex: index, anchorID: nil)
                return
            }
        }
        pendingChapterScroll = position.scrollY
        if hasTarget {
            var next = position
            next.page = index + 1
            pendingReveal = next
        }
        showSection(index: index)
    }

    private func revealWebTarget(_ position: ReadingPosition, sectionIndex: Int?, anchorID: String?) {
        var opts: [String: Any] = [:]
        if let id = position.annotationID, !id.isEmpty { opts["id"] = id }
        if let quote = position.quote, !quote.isEmpty { opts["quote"] = quote }
        if let prefix = position.prefix, !prefix.isEmpty { opts["prefix"] = prefix }
        if let suffix = position.suffix, !suffix.isEmpty { opts["suffix"] = suffix }
        if let sectionIndex { opts["sectionIndex"] = sectionIndex }
        if let anchorID, !anchorID.isEmpty { opts["anchor"] = anchorID }
        if position.readsOn { opts["readsOn"] = true }
        guard let webView else { return }
        webView.callAsyncJavaScript(
            "return window.readerRevealTarget ? window.readerRevealTarget(opts) : null;",
            arguments: ["opts": opts], in: nil, in: .page
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, case .success(let value) = result, let info = value as? [String: Any] else { return }
                if let idx = WebBridgeMessage.parseInt(info["index"]) {
                    self.applySection(idx)
                }
                if let scrollY = (info["scrollY"] as? NSNumber)?.doubleValue {
                    self.chapterScroll = scrollY
                    guard self.publishesPosition else { return }
                    let place = ReadingPosition(page: self.chapterIndex + 1, scrollY: scrollY)
                    if self.session.viewRestorePending { self.session.setOpeningPosition(place) } else { self.session.rememberScroll(place) }
                }
            }
        }
    }

    func showInPane(_ position: ReadingPosition) {
        reveal(position)
    }

    func publishCurrentPosition() {
        guard publishesPosition else { return }
        applySection(displayedSpineIndex)
        if !session.viewRestorePending {
            session.rememberScroll(ReadingPosition(page: chapterIndex + 1, scrollY: chapterScroll))
        }
    }

    func capturePositionForSave() {
        guard publishesPosition, spineLoaded, acceptSpineReports, !session.viewRestorePending else { return }
        session.rememberScroll(ReadingPosition(page: chapterIndex + 1, scrollY: chapterScroll))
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
        let matched = link.id.flatMap { session.annotation(matching: $0) }
        let quote = matched?.quote ?? ""
        let prefix = matched?.highlight?.prefix ?? matched?.note?.prefix
        let suffix = matched?.highlight?.suffix ?? matched?.note?.suffix
        if let location = link.location, let anchor = MarkdownAnchor(value: location) {
            reveal(ReadingPosition(
                cfi: anchor.rawValue,
                quote: quote.isEmpty ? nil : quote,
                prefix: prefix,
                suffix: suffix,
                annotationID: matched?.id ?? link.id
            ))
        } else if let location = link.location, let cfi = EPUBCFI(value: location), let index = cfi.spineIndex {
            reveal(ReadingPosition(
                page: index + 1,
                cfi: cfi.value,
                quote: quote.isEmpty ? nil : quote,
                prefix: prefix,
                suffix: suffix,
                annotationID: matched?.id ?? link.id
            ))
        } else {
            scrollToCurrentSection()
            if !quote.isEmpty { flash(quote) }
        }
    }

    func scrollToAnchor(_ anchor: String) {
        guard let webView else { return }
        webView.callAsyncJavaScript(
            "return window.readerScrollToAnchor ? window.readerScrollToAnchor(anchor) : null;",
            arguments: ["anchor": anchor], in: nil, in: .page
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, case .success(let value) = result, let info = value as? [String: Any] else { return }
                if let idx = WebBridgeMessage.parseInt(info["index"]) {
                    self.applySection(idx)
                }
                if let scrollY = (info["scrollY"] as? NSNumber)?.doubleValue {
                    self.chapterScroll = scrollY
                    if self.publishesPosition, !self.session.viewRestorePending {
                        self.session.rememberScroll(ReadingPosition(page: self.chapterIndex + 1, scrollY: scrollY))
                    }
                }
            }
        }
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
        let targetScroll = pendingChapterScroll ?? 0
        chapterScroll = targetScroll
        applySection(index)
        if publishesPosition, !session.viewRestorePending {
            session.rememberScroll(ReadingPosition(page: index + 1, scrollY: targetScroll))
        }
        guard hasLoadedDocument else { return }
        if let anchor = session.articleAnchor(at: index) {
            if let fraction = pendingChapterScroll {
                pendingChapterScroll = nil
                restoreWebScroll(sectionIndex: index, fraction: fraction)
            } else {
                scrollToAnchor(anchor.anchorID)
            }
        } else if let epub = session.epub, epub.spine.indices.contains(index) {
            if session.continuous && spineLoaded {
                scrollToSpine(epub.spine[index].id)
            } else if spineLoaded, loadedSpineIndices.contains(index), let fraction = pendingChapterScroll {
                pendingChapterScroll = nil
                restoreWebScroll(sectionIndex: index, fraction: fraction)
            } else {
                loadDocument()
            }
        }
    }

    func restoreWebScroll(sectionIndex: Int, fraction: Double) {
        acceptSpineReports = false
        let clamped = min(max(fraction, 0), 1)
        call("window.readerRestoreScroll && window.readerRestoreScroll(index, fraction)", [
            "index": sectionIndex,
            "fraction": clamped,
        ])
        let generation = healthMonitor.loadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, generation == self.healthMonitor.loadGeneration, self.spineLoaded else { return }
            self.acceptSpineReports = true
        }
    }

    func scrollToCurrentSection() {
        guard session.isArticle || session.continuous else { return }
        let index = min(max(session.page - 1, 0), max(session.pageCount - 1, 0))
        // The top of a Markdown file includes its properties, so section one stays put.
        if session.isArticle && index == 0 { return applySection(0) }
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
        if session.isArticle, let text = session.bookText {
            guard text.pages.indices.contains(index) else { return }
            count = text.pages.count
            title = text.pages[index].section ?? text.title
        } else if let epub = session.epub, epub.spine.indices.contains(index) {
            let placement = cachedSpinePlacements.indices.contains(index) ? cachedSpinePlacements[index] : SpinePlacement(title: epub.spine[index].title, chapter: nil)
            count = epub.spine.count
            title = placement.title.isEmpty ? epub.spine[index].title : placement.title
        } else {
            return
        }
        let changed = displayedSpineIndex != index
            || chapterIndex != index
            || (publishesPosition && (session.page != index + 1 || session.pageCount != count || session.sectionTitle != title))
        displayedSpineIndex = index
        chapterIndex = index
        guard changed else { return }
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
