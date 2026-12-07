import AppKit
import PDFKit
import ReaderCore
import UniformTypeIdentifiers

protocol ReaderSessionPresenting: AnyObject {
    func isActivePresenter(for session: ReaderSession) -> Bool
    func presenterDidChangePage(for session: ReaderSession)
    func presenterPresentToast(_ text: String?, for session: ReaderSession)
    func presenterPresentNote(_ id: String, for session: ReaderSession)
    func presenterPresentLookup(for session: ReaderSession)
    func presenterRevealInObsidian(id: String?, for session: ReaderSession)
    func presenterDismissNoteEditors(_ tokens: [NoteEditToken], for session: ReaderSession)
    func presenterReadFromSelection(for session: ReaderSession)
    func presenterCaptureSelection(for session: ReaderSession, done: @escaping () -> Void)
    func presenterApplyChrome(for session: ReaderSession)
}

final class ReaderSession: ObservableObject {
    let bookURL: URL
    let bookKind: BookKind
    var bookData: Data
    var fingerprint: String
    var package: SidecarPackage
    /// Last sidecar state loaded from or written to disk, used as the 3-way merge baseline.
    var lastSyncedSidecarPackage: SidecarPackage
    /// Per-file SHA-256 digests at the last load or save of `directory`.
    var lastSidecarDiskSnapshot: SidecarDiskSnapshot
    var directory: String
    var placement: Placement
    var globalMarks: [MarkEntry]

    @Published var notice: String?
    @Published var offerMoveTo: String?
    @Published var needsReanchor: Bool
    @Published var toast: String?
    @Published var concepts: [Concept] = []
    @Published var askTurns: [AskTurn] = []
    @Published var askThreadFocus: SelectionContext?
    @Published var askFocusPinned = false
    var askPromptHistory: [String] = []
    var askGeneration = 0
    var usesVault = false
    var vaultName: String?
    var vaultRoot: String?
    var bookFolder: String?
    @Published var tutorAvailable = false
    @Published var claudeSessionID: String?
    /// Schedules a vault write.
    var onVaultFlush: (() -> Void)?
    /// Writes vault notes immediately (⌘S). `onVaultFlush` only schedules a short debounce.
    var onVaultSave: (() -> Void)?
    /// Writes the vault before returning. Pass false to write only when a write is scheduled.
    var onVaultFlushNow: ((_ force: Bool) throws -> Void)?
    /// Rewrites the vault with the locations found again after the book's text changed.
    var onVaultRelocate: (() -> Void)?
    /// What the sidecar records while it stands in for the vault.
    var vaultFallbackState: (() -> PausedVaultState)?
    /// Closes editors whose note was removed or replaced.
    var onDismissNoteEditors: (([NoteEditToken]) -> Void)?
    /// True while the sidecar is behind memory.
    var sidecarNeedsWrite = false
    /// AppKit/WebKit refresh the current passage, then run the action. PDF is synchronous.
    var onCaptureSelection: ((@escaping () -> Void) -> Void)?
    var onSaveVaultState: (() -> Void)?
    /// Suppresses the vault folder watcher briefly around Reader's own non-note writes (e.g. tutor logs).
    var onVaultHoldOwnWrite: (() -> Void)?
    /// Starts Read Aloud at `selection`.
    var onReadFromSelection: (() -> Void)?
    var onInsertConcept: ((Concept) -> Void)?
    @Published var vaultNotesFolder = "notes"
    @Published var vaultVocabularyFile = ""
    @Published var vaultEnabled = true
    var vaultLoose = false
    @Published var askTarget: AskTarget {
        didSet {
            if case .provider(let chosen) = askTarget, provider != chosen {
                provider = chosen
            }
        }
    }
    @Published var focusQuestion = 0
    @Published var aiSetup: String?
    var onApplyChrome: (() -> Void)?
    var pendingReaderLink: ReaderLink?
    @Published var sidebar: SidebarMode
    @Published var panelVisible: Bool
    @Published var panelTab: PanelTab
    @Published var continuous: Bool
    @Published var twoPages: Bool
    @Published var fitMode: FitMode
    @Published var zoom: Double
    @Published var page: Int
    @Published var pageCount: Int
    @Published var sectionTitle: String
    @Published var outline: [OutlineRow]
    @Published var selection: SelectionContext?
    @Published var lookup: LookupPresentation?
    @Published var question: String = ""
    @Published var answer: String = ""
    @Published var chat: [ReaderChatLine] = []
    var chatQuote = ""
    @Published var answerLabel: String = ""
    @Published var asking: Bool = false
    @Published var findQuery: String = ""
    @Published var searchHits: [SearchHit] = []
    @Published var searchIndex = 0
    var sidebarBeforeSearch: SidebarMode?
    @Published var findMatches: [String] = []
    @Published var expandedNotes: Set<String> = []
    @Published var annotationQuery = ""
    @Published var annotationFilter: AnnotationKind = .all
    @Published var annotationSortRecent = false
    @Published var annotationSelection = Set<String>()
    @Published var wordSelection = Set<String>()
    @Published var markSelection = Set<String>()
    var deletedAnnotationIDs = Set<String>()
    var deletedWordIDs = Set<String>()
    var deletedWordNames: [String: String] = [:]
    var deletingAnnotations = false
    @Published var annotationRevision = 0
    @Published var showMarginNotes = false
    var onPresentNote: ((String) -> Void)?
    var onPresentLookup: (() -> Void)?
    var onRevealInObsidian: ((String?) -> Void)?
    var onRelocateNotes: ((String, String, Bool) -> Void)?
    var noteSaveTimer: Timer?
    var noteEdits = NoteEditBuffer()
    /// Bumps when an editor loses its note, so views drop it.
    @Published var noteEditGeneration = 0
    var chatAnchor: SelectionContext?
    @Published var provider: ProviderID
    @Published var settings: AISettings

    @Published private(set) var loadedDocument: LoadedDocument

    var pdfDocument: PDFDocument? {
        if case .pdf(let doc) = loadedDocument { return doc }
        return nil
    }
    var epub: EPUBBook? {
        if case .epub(let book, _) = loadedDocument { return book }
        return nil
    }
    var epubRoot: URL? {
        if case .epub(_, let root) = loadedDocument { return root }
        return nil
    }
    var markdown: MarkdownDocumentModel? {
        if case .markdown(let model) = loadedDocument { return model }
        return nil
    }
    /// A heading to scroll to once the document is on screen.
    var pendingAnchor: String?
    var bookText: BookText?
    var bookTextTask: Task<BookText?, Never>?
    var pdfPassword: String?
    var onDirty: (() -> Void)?
    var onPageChange: (() -> Void)?
    var onAnnotationsChanged: (() -> Void)?
    var onSyncNeeded: (() -> Void)?
    var onNoteEditEnded: (() -> Void)?
    var annotationObservers: [ObjectIdentifier: () -> Void] = [:]
    private struct WeakPresenter {
        weak var value: ReaderSessionPresenting?
    }
    private var presenters: [ObjectIdentifier: WeakPresenter] = [:]
    var onToast: ((String?) -> Void)?
    var pendingMarkReveal: ReadingPosition?
    weak var undoManager: UndoManager?
    /// True when `state.json` already existed. A first open fits the page width.
    let hasSavedViewState: Bool
    /// Stays true until the saved page and window frame have been applied, so layout cannot overwrite them.
    var viewRestorePending: Bool
    var navigation = NavigationHistory()
    var markChord = MarkChord.idle
    var lastLookupUndo: WordUndo?
    var lastLookupSelection: SelectionContext?
    var lastLookupTerm: String?
    var lookupGeneration = 0
    var runner: CommandRunning = AppEnvironment.current.makeCommandRunner()
    var lookupRunner: CommandRunning = AppEnvironment.current.makeCommandRunner()
    var noteSuggestRunner: CommandRunning = AppEnvironment.current.makeCommandRunner()
    var activeAskTask: Task<Void, Never>?
    var noteSuggestTask: Task<Void, Never>?
    var lastAnnotationHit: String?
    var settingsObserver: NSObjectProtocol?
    var toastTimer: Timer?
    var viewStateTimer: Timer?
    var isClosed = false
    let globalObserver = UUID()
    let globalHub = GlobalMarkHub.shared

    var isPDF: Bool { bookKind == .pdf }
    var isEPUB: Bool { bookKind == .epub }
    var isMarkdown: Bool { bookKind == .markdown }
    var isWebDocument: Bool { !isPDF }
    /// False outside a vault, and while saving to the vault is paused. Edits then go to the sidecar.
    var writesToVault: Bool { usesVault && vaultEnabled }

    var notes: [NoteEntry] { package.notes.notes }
    var words: [WordEntry] { package.words.words }
    var highlights: [HighlightEntry] { package.highlights.highlights }
    var marks: [MarkEntry] { package.marks.marks }
    var bookmarks: [Bookmark] { package.state.bookmarks }

    init(bookURL: URL, bookData: Data, fingerprint: String? = nil, open: OpenResult) {
        self.bookURL = bookURL
        self.bookKind = BookKind.from(path: bookURL.path) ?? .pdf
        self.bookData = bookData
        self.fingerprint = fingerprint ?? SHA256.fingerprint(bookData)
        let env = AppEnvironment.current
        let fs = env.fs
        self.package = open.package
        self.lastSyncedSidecarPackage = open.package.pruningBlankNotes()
        self.lastSidecarDiskSnapshot = SidecarDiskSnapshot.capture(directory: open.directory, fs: fs)
        self.directory = open.directory
        self.placement = open.placement
        self.notice = open.notice
        self.offerMoveTo = open.offerMoveTo
        self.needsReanchor = open.needsReanchor
        self.hasSavedViewState = open.hasSavedViewState
        self.viewRestorePending = open.hasSavedViewState
        let state = open.package.state
        self.sidebar = state.sidebar
        self.panelVisible = state.panelVisible
        self.panelTab = state.panelTab
        self.continuous = state.continuous
        self.twoPages = state.twoPages
        self.fitMode = state.fitMode
        self.zoom = state.zoom
        self.page = max(state.page, 1)
        self.showMarginNotes = state.showMarginNotes
        self.pageCount = 1
        self.sectionTitle = ""
        self.outline = []
        let loadedSettings = env.settings.load()
        self.settings = loadedSettings
        self.provider = loadedSettings.defaultProvider
        self.askTarget = .provider(loadedSettings.defaultProvider)
        self.loadedDocument = .failed(kind: self.bookKind, message: "")
        globalHub.ensureLoaded(applicationSupport: env.ensureDirectory(env.paths.support), fs: fs)
        self.globalMarks = globalHub.marks
        self.settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let previousDefault = self.settings.defaultProvider
            let refreshed = AppEnvironment.current.settings.load()
            self.settings = refreshed
            if self.provider == previousDefault {
                self.provider = refreshed.defaultProvider
            }
            if self.askTarget == .provider(previousDefault) {
                self.askTarget = self.tutorAvailable ? .tutor : .provider(refreshed.defaultProvider)
            }
        }
        globalHub.observe(globalObserver) { [weak self] marks in
            guard let self else { return }
            self.globalMarks = marks
            self.objectWillChange.send()
        }
        switch bookKind {
        case .pdf: loadPDF()
        case .epub: loadEPUB()
        case .markdown: loadMarkdown()
        }
        prepareBookText()
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        globalHub.unobserve(globalObserver)
        toastTimer?.invalidate()
        viewStateTimer?.invalidate()
        noteSaveTimer?.invalidate()
        activeAskTask?.cancel()
        noteSuggestTask?.cancel()
        bookTextTask?.cancel()
        runner.cancel()
        lookupRunner.cancel()
        noteSuggestRunner.cancel()
    }

    /// Each pane registers itself. A new highlight then repaints every view of this book.
    func watchAnnotations(_ owner: AnyObject, perform update: @escaping () -> Void) {
        annotationObservers[ObjectIdentifier(owner)] = update
    }

    func unwatchAnnotations(_ owner: AnyObject) {
        annotationObservers.removeValue(forKey: ObjectIdentifier(owner))
    }

    func publishAnnotationsChanged() {
        if !annotationObservers.isEmpty {
            AppMetrics.shared.begin(
                .annotationsPaint,
                key: bookURL.path,
                document: bookURL.path,
                info: ["kind": bookKind.rawValue, "highlights": "\(highlights.count)", "notes": "\(notes.count)"]
            )
        }
        onAnnotationsChanged?()
        for update in annotationObservers.values {
            update()
        }
    }

    func attachPresenter(_ presenter: ReaderSessionPresenting) {
        presenters[ObjectIdentifier(presenter)] = WeakPresenter(value: presenter)
        wirePresenterCallbacks()
    }

    func detachPresenter(_ presenter: ReaderSessionPresenting) {
        presenters.removeValue(forKey: ObjectIdentifier(presenter))
    }

    private func activePresenter() -> ReaderSessionPresenting? {
        let live = allPresenters()
        return live.first(where: { $0.isActivePresenter(for: self) }) ?? live.first
    }

    private func allPresenters() -> [ReaderSessionPresenting] {
        var live: [ReaderSessionPresenting] = []
        var deadKeys: [ObjectIdentifier] = []
        for (key, box) in presenters {
            if let value = box.value {
                live.append(value)
            } else {
                deadKeys.append(key)
            }
        }
        for key in deadKeys { presenters.removeValue(forKey: key) }
        return live
    }

    private func wirePresenterCallbacks() {
        onToast = { [weak self] text in
            guard let self else { return }
            self.activePresenter()?.presenterPresentToast(text, for: self)
        }
        onPresentNote = { [weak self] id in
            guard let self else { return }
            self.activePresenter()?.presenterPresentNote(id, for: self)
        }
        onPresentLookup = { [weak self] in
            guard let self else { return }
            self.activePresenter()?.presenterPresentLookup(for: self)
        }
        onRevealInObsidian = { [weak self] id in
            guard let self else { return }
            self.activePresenter()?.presenterRevealInObsidian(id: id, for: self)
        }
        onDismissNoteEditors = { [weak self] tokens in
            guard let self else { return }
            for presenter in self.allPresenters() {
                presenter.presenterDismissNoteEditors(tokens, for: self)
            }
        }
        onReadFromSelection = { [weak self] in
            guard let self else { return }
            self.activePresenter()?.presenterReadFromSelection(for: self)
        }
        onCaptureSelection = { [weak self] done in
            guard let self else { done(); return }
            if let presenter = self.activePresenter() {
                presenter.presenterCaptureSelection(for: self, done: done)
            } else {
                done()
            }
        }
        onApplyChrome = { [weak self] in
            guard let self else { return }
            self.activePresenter()?.presenterApplyChrome(for: self)
        }
    }

    func notifyPresentersPageChanged() {
        for presenter in allPresenters() {
            presenter.presenterDidChangePage(for: self)
        }
    }

    /// The stored location of the current section in a web document.
    func currentLocation() -> String? {
        if let markdown {
            let index = min(max(page - 1, 0), max(markdown.sections.count - 1, 0))
            guard markdown.sections.indices.contains(index) else { return nil }
            return MarkdownAnchor.make(sectionIndex: index, anchorID: markdown.sections[index].anchorID).rawValue
        }
        guard let epub else { return nil }
        let index = min(max(page - 1, 0), max(epub.spine.count - 1, 0))
        return EPUBCFI.make(spineIndex: index, start: 0, end: 0).value
    }

    /// The current EPUB chapter's CFI. Nil for PDF and Markdown.
    func currentEPUBCFI() -> String? {
        isEPUB ? currentLocation() : nil
    }

    // MARK: - Document Loading

    private func loadPDF() {
        guard let document = PDFDocument(data: bookData) else {
            loadedDocument = .failed(kind: .pdf, message: "Couldn't read this PDF.")
            notice = "Couldn't read this PDF."
            pageCount = 1
            outline = []
            return
        }
        loadedDocument = .pdf(document)
        pageCount = document.pageCount
        outline = Self.outline(of: document)
        applyRotations()
    }

    private func loadEPUB() {
        guard let book = try? EPUBBook(data: bookData) else {
            loadedDocument = .failed(kind: .epub, message: "Couldn't read this EPUB.")
            notice = "Couldn't read this EPUB."
            return
        }
        pageCount = max(book.spine.count, 1)
        outline = book.toc.enumerated().map { index, item in
            OutlineRow(id: "toc-\(index)", title: item.title, page: nil, cfi: item.href, depth: item.depth)
        }
        let env = AppEnvironment.current
        let rootPath = Paths.join(env.ensureDirectory(env.paths.caches), fingerprint.replacingOccurrences(of: ":", with: "-"))
        let markerPath = Paths.join(rootPath, ".extracted")
        let fs = env.fs
        if !fs.exists(markerPath) {
            if (try? ZipArchive.extract(bookData, to: rootPath, fs: fs)) != nil {
                try? fs.writeString(markerPath, "1")
            }
        }
        loadedDocument = .epub(book: book, root: URL(fileURLWithPath: rootPath))
        sectionTitle = book.spine.first?.title ?? book.title
    }

    private func loadMarkdown() {
        let source = String(decoding: bookData, as: UTF8.self)
        let model = MarkdownDocumentModel.parse(source: source, fileName: bookURL.lastPathComponent)
        loadedDocument = .markdown(model)
        pageCount = max(model.sections.count, 1)
        page = min(page, pageCount)
        outline = model.headings.enumerated().map { index, heading in
            OutlineRow(
                id: "md-\(index)-\(heading.id)",
                title: heading.title,
                page: nil,
                cfi: MarkdownAnchor.make(sectionIndex: heading.sectionIndex, anchorID: heading.id).rawValue,
                depth: max(heading.level - 1, 0)
            )
        }
        sectionTitle = model.sections.indices.contains(page - 1) ? model.sections[page - 1].title : model.title
        bookText = model.bookText()
    }

    func reloadMarkdown(data: Data) {
        bookData = data
        fingerprint = SHA256.fingerprint(data)
        loadMarkdown()
        adoptEditedMarkdown()
        onPageChange?()
    }

    func prepareBookText() {
        let env = AppEnvironment.current
        let documentPath = bookURL.path
        // Markdown parses quickly and changes on disk, so its text is never cached.
        if isMarkdown {
            ReaderSignals.emit(
                ReaderSignals.bookTextReady,
                object: self,
                document: documentPath,
                info: [
                    "kind": bookKind.rawValue,
                    "source": "parsed",
                    "pages": "\(bookText?.pages.count ?? 0)",
                ]
            )
            AppMetrics.shared.endBookText(document: documentPath, extraInfo: ["source": "parsed"])
            return
        }
        if isPDF, pdfDocument?.isLocked == true {
            return
        }
        let caches = env.ensureDirectory(env.paths.caches)
        if let cached = BookTextCache.load(caches: caches, fingerprint: fingerprint, fs: env.fs) {
            bookText = cached
            ReaderSignals.emit(
                ReaderSignals.bookTextReady,
                object: self,
                document: documentPath,
                info: [
                    "kind": bookKind.rawValue,
                    "source": "cache",
                    "pages": "\(cached.pages.count)",
                ]
            )
            AppMetrics.shared.endBookText(document: documentPath, extraInfo: ["source": "cache"])
            return
        }
        let title = bookURL.deletingPathExtension().lastPathComponent
        let capturedFingerprint = fingerprint
        let fs = env.fs
        if isPDF {
            let data = bookData
            let capturedOutline = outline
            let capturedPassword = pdfPassword
            bookTextTask?.cancel()
            bookTextTask = Task.detached(priority: .utility) { [weak self] in
                guard let document = PDFDocument(data: data) else { return nil }
                if document.isLocked {
                    guard let capturedPassword, document.unlock(withPassword: capturedPassword) else { return nil }
                }
                var pages: [BookPage] = []
                pages.reserveCapacity(document.pageCount)
                let sections = WordPositionResolver.sectionByPage(outline: capturedOutline, count: document.pageCount)
                for index in 0..<document.pageCount {
                    if Task.isCancelled { return nil }
                    let string = document.page(at: index)?.string ?? ""
                    pages.append(BookPage(marker: "p. \(index + 1)", section: sections[index], text: string, page: index + 1))
                }
                let text = BookText(title: title, pages: pages)
                try? BookTextCache.save(text, caches: caches, fingerprint: capturedFingerprint, fs: fs)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.bookText = text
                    ReaderSignals.emit(
                        ReaderSignals.bookTextReady,
                        object: self,
                        document: documentPath,
                        info: [
                            "kind": "pdf",
                            "source": "extracted",
                            "pages": "\(text.pages.count)",
                        ]
                    )
                    AppMetrics.shared.endBookText(document: documentPath, extraInfo: ["source": "extracted"])
                }
                return text
            }
        } else if let epub {
            let text = epub.bookText()
            bookText = text
            try? BookTextCache.save(text, caches: caches, fingerprint: capturedFingerprint, fs: fs)
            ReaderSignals.emit(
                ReaderSignals.bookTextReady,
                object: self,
                document: documentPath,
                info: [
                    "kind": "epub",
                    "source": "extracted",
                    "pages": "\(text.pages.count)",
                ]
            )
            AppMetrics.shared.endBookText(document: documentPath, extraInfo: ["source": "extracted"])
        }
    }

    static func outline(of document: PDFDocument?) -> [OutlineRow] {
        guard let root = document?.outlineRoot else { return [] }
        var rows: [OutlineRow] = []
        func walk(_ outline: PDFOutline, depth: Int) {
            for index in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: index) else { continue }
                // Many outlines point through a go-to action instead of a destination.
                let target = child.destination?.page ?? (child.action as? PDFActionGoTo)?.destination.page
                let page = target.flatMap { document?.index(for: $0) }.map { $0 + 1 }
                rows.append(OutlineRow(id: "o-\(rows.count)", title: child.label ?? "Untitled", page: page, depth: depth))
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return rows
    }
}
