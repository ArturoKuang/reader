import AppKit
import PDFKit
import ReaderCore

/// Owns incremental `PDFDocument` search state, match stepping, and batched hit publishing
/// for a single `PDFContainerViewController`.
final class PDFFindController {
    private let session: ReaderSession
    private weak var pdfView: PDFView?
    private weak var findBar: NSSearchField?
    private let isSessionOwner: () -> Bool
    private let onClaimSession: () -> Void
    private let onShowFindCount: (_ index: Int, _ total: Int) -> Void
    private let onShowMatch: () -> Void

    private var matches: [PDFSelection] = []
    private var pendingSearchHits: [SearchHit] = []
    private var findFlushTimer: Timer?
    private var matchIndex = 0
    private var pickInitialMatch = false
    private var lastFindQuery = ""
    private var findCommitted = false

    init(
        session: ReaderSession,
        pdfView: PDFView,
        findBar: NSSearchField,
        isSessionOwner: @escaping () -> Bool,
        onClaimSession: @escaping () -> Void,
        onShowFindCount: @escaping (_ index: Int, _ total: Int) -> Void,
        onShowMatch: @escaping () -> Void
    ) {
        self.session = session
        self.pdfView = pdfView
        self.findBar = findBar
        self.isSessionOwner = isSessionOwner
        self.onClaimSession = onClaimSession
        self.onShowFindCount = onShowFindCount
        self.onShowMatch = onShowMatch
    }

    deinit {
        findFlushTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    func observeDocument(_ document: PDFDocument?) {
        NotificationCenter.default.removeObserver(self)
        guard let document else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(foundMatch(_:)), name: .PDFDocumentDidFindMatch, object: document)
        NotificationCenter.default.addObserver(self, selector: #selector(findFinished(_:)), name: .PDFDocumentDidEndFind, object: document)
    }

    func search(_ query: String, explicitAdvance: Bool = true) {
        onClaimSession()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let hasMatches = !matches.isEmpty && matches.first?.string?.localizedCaseInsensitiveContains(trimmed) == true
        let command = FindQuery.command(query: trimmed, previous: lastFindQuery, hasMatches: hasMatches, committed: findCommitted, explicitAdvance: explicitAdvance)
        findBar?.stringValue = trimmed
        session.findQuery = trimmed
        switch command {
        case .begin:
            lastFindQuery = trimmed
            findCommitted = false
            startFind(trimmed)
        case .stay:
            findCommitted = true
        case .step:
            stepMatch(forward: true)
        }
    }

    /// Find Next moves one match. A new search must not call this before the first hit is shown.
    func stepMatch(forward: Bool) {
        let barText = findBar?.stringValue ?? ""
        let query = barText.isEmpty ? session.findQuery : barText
        session.findQuery = query
        onClaimSession()
        guard !query.isEmpty else { return }
        if matches.isEmpty || matches.first?.string?.localizedCaseInsensitiveContains(query) != true {
            lastFindQuery = query
            findCommitted = false
            session.findQuery = query
            startFind(query)
            return
        }
        matchIndex = FindSelection.step(count: matches.count, current: matchIndex, forward: forward)
        session.searchIndex = matchIndex
        onShowFindCount(matchIndex + 1, matches.count)
        showCurrentMatch()
    }

    private func startFind(_ query: String) {
        guard let document = pdfView?.document else { return }
        findFlushTimer?.invalidate()
        findFlushTimer = nil
        matches = []
        pendingSearchHits = []
        matchIndex = 0
        pickInitialMatch = true
        session.searchHits = []
        if session.sidebar != .searchResults { session.sidebarBeforeSearch = session.sidebar }
        session.sidebar = .searchResults
        document.cancelFindString()
        AppMetrics.shared.begin(
            .find,
            key: session.bookURL.path,
            document: session.bookURL.path,
            info: ["kind": "pdf"]
        )
        document.beginFindString(query, withOptions: .caseInsensitive)
    }

    @objc private func foundMatch(_ notification: Notification) {
        guard ownsFind(notification) else { return }
        guard let selection = notification.userInfo?["PDFDocumentFoundSelection"] as? PDFSelection,
              let document = pdfView?.document else { return }
        let index = matches.count
        matches.append(selection)
        pendingSearchHits.append(makeSearchHit(selection, index: index, in: document))
        scheduleFindHitsFlush()
    }

    @objc private func findFinished(_ notification: Notification) {
        guard ownsFind(notification) else { return }
        findFlushTimer?.invalidate()
        findFlushTimer = nil
        if pickInitialMatch, let document = pdfView?.document {
            let pages = matches.map { pageNumber($0, in: document) }
            matchIndex = FindSelection.index(starts: pages, cursor: max(session.page, 1)) ?? 0
            pickInitialMatch = false
        }
        publishHits()
        showCurrentMatch()
        AppMetrics.shared.end(
            .find,
            key: session.bookURL.path,
            extraInfo: ["matches": "\(matches.count)"]
        )
    }

    private func ownsFind(_ notification: Notification) -> Bool {
        guard let document = pdfView?.document else { return false }
        return isSessionOwner() && (notification.object as? PDFDocument) === document
    }

    private func makeSearchHit(_ selection: PDFSelection, index: Int, in document: PDFDocument) -> SearchHit {
        let page = pageNumber(selection, in: document)
        let copy = selection.copy() as? PDFSelection
        copy?.extendForLineBoundaries()
        let snippet = copy?.string ?? selection.string ?? session.findQuery
        let section = session.outline.outlineTitle(atPage: page) ?? ""
        return SearchHit(id: index, page: page, snippet: snippet, section: section)
    }

    private func scheduleFindHitsFlush() {
        guard findFlushTimer == nil else { return }
        let timer = Timer(timeInterval: 0.06, repeats: false) { [weak self] _ in
            self?.findFlushTimer = nil
            self?.publishHits()
        }
        RunLoop.main.add(timer, forMode: .common)
        findFlushTimer = timer
    }

    private func publishHits() {
        session.searchHits = pendingSearchHits
        onShowFindCount(min(matchIndex + 1, max(matches.count, 1)), matches.count)
    }

    private func pageNumber(_ selection: PDFSelection, in document: PDFDocument) -> Int {
        guard let page = selection.pages.first else { return 1 }
        let index = document.index(for: page)
        guard index != NSNotFound, index >= 0, index < document.pageCount else { return 1 }
        return index + 1
    }

    private func showCurrentMatch() {
        guard matches.indices.contains(matchIndex), let pdfView else { return }
        onShowMatch()
        session.searchIndex = matchIndex
        let selection = matches[matchIndex]
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.scrollSelectionToVisible(nil)
    }
}
