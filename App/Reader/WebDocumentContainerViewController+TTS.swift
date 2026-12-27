import AppKit
import ReaderCore
import WebKit

/// A web view that adds "Read Aloud from Here" to its context menu and forwards pinch zoom.
final class ReaderWebView: WKWebView {
    /// Gets the click point in CSS pixels.
    var onReadAloudFromHere: ((CGPoint) -> Void)?
    var onMagnify: ((NSEvent) -> Void)?
    var onSmartMagnify: (() -> Void)?
    weak var session: ReaderSession? {
        didSet { highlightMenu.session = session }
    }
    /// The highlight under the last right-click, reported by the page's `contextmenu` event.
    var contextHighlightID: String?
    private let highlightMenu = HighlightContextMenuBuilder()
    private var contextPoint = CGPoint.zero
    static let readAloudTitle = "Read Aloud from Here"

    // WebKit answers Back and Forward for its own history, which a book does not have.
    override func goBack(_ sender: Any?) { (window?.windowController as? ReaderWindowController)?.goBack(sender) }
    override func goForward(_ sender: Any?) { (window?.windowController as? ReaderWindowController)?.goForward(sender) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(goBack(_:)): session?.navigation.canGoBack == true
        case #selector(goForward(_:)): session?.navigation.canGoForward == true
        default: super.validateUserInterfaceItem(item)
        }
    }

    override func magnify(with event: NSEvent) {
        if let onMagnify {
            onMagnify(event)
            return
        }
        super.magnify(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        if let onSmartMagnify {
            onSmartMagnify()
            return
        }
        super.smartMagnify(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        // The page reports the target again; an old answer must not outlive its click.
        contextHighlightID = nil
        super.rightMouseDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let point = convert(event.locationInWindow, from: nil)
        contextPoint = CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
        menu.items.filter { $0.title == Self.readAloudTitle }.forEach { menu.removeItem($0) }
        let item = NSMenuItem(title: Self.readAloudTitle, action: #selector(readAloudFromHere(_:)), keyEquivalent: "")
        AppShortcuts.apply(.readAloud, to: item)
        item.target = self
        if let id = contextHighlightID, session?.annotation(matching: id) != nil {
            // The same menu as a PDF highlight, with reading aloud below it.
            menu.removeAllItems()
            let source = highlightMenu.menu(for: id)
            for entry in source.items {
                source.removeItem(entry)
                menu.addItem(entry)
            }
            menu.addItem(.separator())
            menu.addItem(item)
            return
        }
        // Below Copy and Look Up when WebKit offers them, otherwise first.
        let anchor = menu.items.lastIndex { item in
            let identifier = item.identifier?.rawValue ?? ""
            return identifier == "WKMenuItemIdentifierCopy" || identifier == "WKMenuItemIdentifierLookUp"
                || item.title == "Copy" || item.title.hasPrefix("Look Up")
        }
        if let anchor {
            menu.insertItem(item, at: anchor + 1)
        } else {
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
        }
    }

    @objc private func readAloudFromHere(_ sender: Any?) {
        onReadAloudFromHere?(contextPoint)
    }
}

/// What the page last painted, so it can be repainted after a page load or a scroll back.
struct TTSWebHighlight: Equatable {
    var section: Int
    var sentence: TTSUTF16Range
    var word: TTSUTF16Range?
}

/// Read Aloud for EPUB and Markdown. The page does the painting (`WebTTSScript`);
/// the plan is built from the same DOM text it paints against.
extension WebDocumentContainerViewController: TTSDocumentBridge {
    // MARK: Plan

    var isTTSDocumentLoading: Bool { !spineLoaded }

    func buildTTSChapters(completion: @escaping ([TTSChapterPlan]) -> Void) {
        guard let webView, spineLoaded else { return completion([]) }
        let titles = ttsSectionTitles()
        webView.callAsyncJavaScript(
            "return { sections: window.readerTTSExtractSections(extra), viewport: window.readerTTSViewportStart() };",
            arguments: ["extra": offscreenSpineSections()], in: nil, in: .page
        ) { [weak self] result in
            guard let self, case .success(let value) = result, let object = value as? [String: Any],
                  let rows = object["sections"] as? [[String: Any]] else { return completion([]) }
            self.ttsViewport = self.viewportPosition(object["viewport"])
            let sources = rows.compactMap { row -> TTSTextPlanner.WebSectionSource? in
                guard let index = WebBridgeMessage.parseInt(row["index"]), let text = (row["text"] as? String)?.nativeUTF8Copy else { return nil }
                return TTSTextPlanner.WebSectionSource(sectionIndex: index, title: titles(index), text: text)
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let plans = TTSTextPlanner.planWeb(sections: sources)
                DispatchQueue.main.async { completion(plans) }
            }
        }
    }

    /// The spine items that are not in the page. Single and two-page EPUB load only one or two,
    /// and the voice still has to read on from them; the page parses these without showing them.
    private func offscreenSpineSections() -> [[String: Any]] {
        guard let epub = session.epub, !session.continuous else { return [] }
        let loaded = loadedSpineIndices
        return epub.spine.enumerated().compactMap { index, item in
            guard !loaded.contains(index), epub.xhtml(for: item.href) != nil else { return nil }
            return ["index": index, "html": WebHTMLBuilder.spineSectionHTML(item, in: epub)]
        }
    }

    private func ttsSectionTitles() -> (Int) -> String {
        if session.isArticle {
            let titles = session.webSectionTitles
            let fallback = session.bookText?.title ?? ""
            return { index in
                titles.indices.contains(index) && !titles[index].isEmpty ? titles[index] : fallback
            }
        }
        guard let epub = session.epub else { return { _ in "" } }
        let placements = SpineChapters.placements(spine: epub.spine, toc: epub.toc)
        return { index in
            guard placements.indices.contains(index) else { return "Section \(index + 1)" }
            let title = placements[index].title.isEmpty ? epub.spine[index].title : placements[index].title
            return title.isEmpty ? "Section \(index + 1)" : title
        }
    }

    /// `buildTTSChapters` read the viewport in the same page round trip as the text,
    /// because a page can only be asked asynchronously.
    func currentTTSViewportStart(in chapters: [TTSChapterPlan]) -> (chapterIndex: Int, segmentIndex: Int, utf16Offset: Int) {
        var first: (chapterIndex: Int, segmentIndex: Int, utf16Offset: Int)?
        var last = first
        for (chapterIndex, chapter) in chapters.enumerated() {
            for (segmentIndex, segment) in chapter.segments.enumerated() {
                guard case .web(let section, let start, let length) = segment.locator else { continue }
                first = first ?? (chapterIndex, segmentIndex, 0)
                last = (chapterIndex, segmentIndex, 0)
                guard let viewport = ttsViewport, section >= viewport.section else { continue }
                if section > viewport.section { return (chapterIndex, segmentIndex, 0) }
                guard start + length > viewport.offset else { continue }
                // Begin at a word, not in the middle of one.
                let inside = max(viewport.offset - start, 0)
                if inside == 0 { return (chapterIndex, segmentIndex, 0) }
                if let word = segment.wordRanges.first(where: { $0.end > inside }) {
                    return (chapterIndex, segmentIndex, word.location)
                }
                // Only punctuation is left: the next sentence, or this one's last word at the very end.
                last = (chapterIndex, segmentIndex, segment.wordRanges.last?.location ?? 0)
            }
        }
        // Past the end of the text, the last sentence is the nearest one.
        return (ttsViewport == nil ? first : last) ?? (0, 0, 0)
    }

    func resolveCurrentTTSViewportStart(in chapters: [TTSChapterPlan], completion: @escaping ((chapterIndex: Int, segmentIndex: Int, utf16Offset: Int)) -> Void) {
        guard let webView, spineLoaded else { return completion(currentTTSViewportStart(in: chapters)) }
        webView.callAsyncJavaScript(
            "return window.readerTTSViewportStart ? window.readerTTSViewportStart() : null;",
            arguments: [:], in: nil, in: .page
        ) { [weak self] result in
            guard let self else { return }
            if case .success(let value) = result { self.ttsViewport = self.viewportPosition(value) }
            completion(self.currentTTSViewportStart(in: chapters))
        }
    }

    private func viewportPosition(_ value: Any?) -> (section: Int, offset: Int)? {
        WebBridgeMessage.parseTTSPosition(value).map { ($0.pageOrSection, $0.utf16Offset) }
    }

    // MARK: Highlight

    func applyTTSHighlight(chapter: TTSChapterPlan, segment: TTSDocumentSegment, wordRangeInSegment: NSRange?, intent: TTSScrollIntent) {
        guard case .web(let section, let offset, let length) = segment.locator else { return }
        let highlight = TTSWebHighlight(
            section: section,
            sentence: TTSUTF16Range(location: offset, length: length),
            word: wordRangeInSegment.map { segment.locator.sourceRange(forSegmentRange: TTSUTF16Range($0)) }
        )
        ttsActiveHighlight = highlight
        // A page still loading for the voice picks up the newest request when it finishes.
        ttsPendingScroll = ttsPendingScroll?.merging(section: section, intent: intent)
        paint(highlight, intent: intent)
    }

    private func paint(_ highlight: TTSWebHighlight, intent: TTSScrollIntent) {
        if session.epub != nil, !session.continuous, !loadedSpineIndices.contains(highlight.section) {
            if intent != .none { loadSectionForTTS(highlight.section, intent: intent) }
            return
        }
        guard let webView, spineLoaded else { return }
        let word = highlight.word
        webView.callAsyncJavaScript(
            "return window.readerTTSHighlight(section, sentenceStart, sentenceLength, wordStart, wordLength, intent);",
            arguments: [
                "section": highlight.section, "sentenceStart": highlight.sentence.location, "sentenceLength": highlight.sentence.length,
                "wordStart": word?.location ?? -1, "wordLength": word?.length ?? 0, "intent": intent.rawValue,
            ],
            in: nil, in: .page
        ) { [weak self] result in
            guard let self, case .success(let status) = result else { return }
            switch status as? String {
            case "missing":
                // Gate section loads on section equality so rapid word advances inside the
                // target section never drop the pending section turn.
                if intent != .none, self.ttsActiveHighlight?.section == highlight.section {
                    self.loadSectionForTTS(highlight.section, intent: intent)
                }
            case "stale":
                if self.ttsActiveHighlight == highlight { self.onTTSContentInvalidated?() }
            default:
                break
            }
        }
    }

    private func loadSectionForTTS(_ index: Int, intent: TTSScrollIntent) {
        guard session.epub != nil, !session.continuous, ttsPendingScroll?.section != index else { return }
        ttsPendingScroll = TTSPendingScroll(section: index, intent: intent)
        showSection(index: index)
    }

    /// The reader turned or jumped somewhere, so the voice no longer owns the view.
    func userNavigatedDuringTTS() {
        guard ttsBottomInset > 0 else { return }
        ttsPendingScroll = nil
        onManualScrollDuringTTS?()
    }

    /// A new page replaces the old one's TTS state, so put it back. It scrolls when the
    /// voice asked for this load or the view is following the text. True when the voice
    /// decides where the new page sits, so the caller must not scroll it elsewhere.
    func resumeTTSAfterLoad() -> Bool {
        let pending = ttsPendingScroll
        ttsPendingScroll = nil
        guard ttsBottomInset > 0 else { return false }
        webView?.evaluateJavaScript("window.readerTTSSetBottomInset(\(Double(ttsBottomInset)))")
        if let window = view.window?.windowController as? ReaderWindowController {
            setTTSSpotlight(window.tts.state.spotlightEnabled)
        }
        guard let highlight = ttsActiveHighlight else { return false }
        let follows = ttsFollowsText
        paint(highlight, intent: follows ? .recenter : pending?.intent ?? .none)
        return follows
    }

    private var ttsFollowsText: Bool {
        guard ttsBottomInset > 0, let window = view.window?.windowController as? ReaderWindowController else { return false }
        return window.tts.state.autoScrollEnabled
    }

    /// Scrolling that the app is about to do must not read as the reader leaving the voice.
    func guardTTSProgrammaticScroll() {
        guard ttsBottomInset > 0 else { return }
        webView?.evaluateJavaScript("window.__readerTTSProgrammaticUntil = performance.now() + 800")
    }

    /// Before a layout change reloads the page: load the spine item the voice is in.
    func aimTTSReloadAtVoice() {
        guard ttsFollowsText, let section = ttsActiveHighlight?.section else { return }
        ttsPendingScroll = TTSPendingScroll(section: section, intent: .recenter)
    }

    /// After an in-place restyle moved the text.
    func followTTSAfterRestyle() {
        if ttsFollowsText { scrollToActiveTTSHighlight(animated: false) }
    }

    func clearTTSHighlight() {
        ttsActiveHighlight = nil
        ttsPendingScroll = nil
        webView?.evaluateJavaScript("window.readerTTSClear && window.readerTTSClear()")
        clearTTSSelection()
    }

    func setTTSSpotlight(_ enabled: Bool) {
        let flag = enabled ? "true" : "false"
        webView?.evaluateJavaScript("window.readerTTSSetSpotlight && window.readerTTSSetSpotlight(\(flag))")
    }

    func clearTTSSelection() {
        session.selection = nil
        webView?.evaluateJavaScript("window.getSelection().removeAllRanges()")
    }

    func selectText(at locator: TTSSegmentLocator, completion: @escaping (Bool) -> Void) {
        guard let webView, case .web(let section, let start, let length) = locator else { return completion(false) }
        webView.callAsyncJavaScript(
            "return window.readerTTSSelect(section, start, length);",
            arguments: ["section": section, "start": start, "length": length], in: nil, in: .page
        ) { [weak self] result in
            guard let self, case .success(let found) = result, found as? Bool == true else { return completion(false) }
            self.captureSelection { [weak self] in completion(self?.session.selection != nil) }
        }
    }

    func scrollToActiveTTSHighlight(animated: Bool) {
        guard let highlight = ttsActiveHighlight, let webView else { return }
        if session.epub != nil, !session.continuous, !loadedSpineIndices.contains(highlight.section) {
            loadSectionForTTS(highlight.section, intent: .recenter)
            return
        }
        webView.callAsyncJavaScript("return window.readerTTSScrollToActive ? window.readerTTSScrollToActive(animated) : false;", arguments: ["animated": animated], in: nil, in: .page) { [weak self] result in
            guard let self, self.ttsActiveHighlight?.section == highlight.section,
                  case .success(let value) = result, (value as? Bool) != true else { return }
            // Nothing painted on this page yet; paint and center.
            self.paint(self.ttsActiveHighlight ?? highlight, intent: .recenter)
        }
    }

    func setTTSBottomInset(_ inset: CGFloat) {
        ttsBottomInset = inset
        if inset == 0 { ttsViewport = nil }
        webView?.evaluateJavaScript("window.readerTTSSetBottomInset(\(Double(inset)))")
    }

    var preferredTTSAppearanceIsDark: Bool {
        (view.window?.effectiveAppearance ?? view.effectiveAppearance).bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // MARK: Read from here

    /// Reads from the selection if the point is inside it, otherwise from the text at the
    /// point. A selection somewhere else is never reused.
    func readAloudFromContextMenu(at point: CGPoint) {
        guard let webView else { return }
        webView.callAsyncJavaScript(
            "return window.readerTTSOffsetAt ? window.readerTTSOffsetAt(x, y) : null;",
            arguments: ["x": Double(point.x), "y": Double(point.y)], in: nil, in: .page
        ) { [weak self] result in
            guard let self, let window = self.view.window?.windowController as? ReaderWindowController else { return }
            guard case .success(let value) = result, let object = value as? [String: Any] else {
                return window.startReading(.viewport, in: self, key: nil)
            }
            if object["inSelection"] as? Bool == true {
                self.captureSelection { [weak self, weak window] in
                    guard let self, let selection = self.session.selection else { return }
                    window?.startReading(from: selection, in: self)
                }
                return
            }
            self.startReading(atPageHit: WebBridgeMessage.parseTTSHit(object), in: window)
        }
    }

    /// A plain click on the page while this pane is being read.
    func seekReadAloud(toClick hit: WebTTSHit) {
        guard ttsBottomInset > 0, let window = view.window?.windowController as? ReaderWindowController else { return }
        clearTTSSelection()
        startReading(atPageHit: hit, in: window)
    }

    /// Starts at the position `readerTTSOffsetAt` found, with the word there as the fallback.
    private func startReading(atPageHit hit: WebTTSHit, in window: ReaderWindowController) {
        let quote = TTSQuoteAnchor(text: hit.text, prefix: hit.prefix, suffix: hit.suffix, pageOrSection: hit.sectionIndex)
        let anchor: TTSStartAnchor = hit.sectionIndex.map {
            .position(pageOrSection: $0, utf16Offset: hit.position?.utf16Offset, fallback: quote)
        } ?? .quote(quote)
        let key = TTSStartKey(pane: ObjectIdentifier(self), position: hit.position, text: hit.text)
        window.startReading(anchor, in: self, key: key)
    }
}
