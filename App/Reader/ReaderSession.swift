import AppKit
import PDFKit
import ReaderCore
import UniformTypeIdentifiers

protocol ReaderSessionPresenting: AnyObject {
    func isActivePresenter(for session: ReaderSession) -> Bool
    func presenterDidChangePage(for session: ReaderSession)
    /// Back or Forward has somewhere new to go, or nowhere left.
    func presenterDidChangeHistory(for session: ReaderSession)
    func presenterPresentToast(_ text: String?, for session: ReaderSession)
    func presenterPresentNote(_ id: String, for session: ReaderSession)
    func presenterLookUp(for session: ReaderSession)
    func presenterRevealInObsidian(id: String?, for session: ReaderSession)
    func presenterDismissNoteEditors(_ tokens: [NoteEditToken], for session: ReaderSession)
    func presenterReadFromSelection(for session: ReaderSession)
    func presenterCaptureSelection(for session: ReaderSession, done: @escaping () -> Void)
    func presenterApplyChrome(for session: ReaderSession)
    func presenterLineInView(for session: ReaderSession) -> String?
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
    @Published var chapterBriefState: ChapterBriefLoadState = .idle
    @Published var unpackState: UnpackPassageLoadState = .idle
    @Published var recallAIState: RecallAIState = .idle
    var unpackCache = UnpackCache()
    var helpCache = HelpCache()
    /// Words the reader closed help on without keeping, by passage. They are there when help opens again.
    var unfinishedNotes: [String: (question: String, words: String)] = [:]
    var askPromptHistory: [String] = []
    var askGeneration = 0
    var usesVault = false
    var vaultName: String?
    var vaultRoot: String?
    var bookFolder: String?
    @Published var tutorAvailable = false
    @Published var claudeSessionID: String?
    /// Typed bridge to `VaultCoordinator` (replaces scattered vault closures).
    weak var vaultBridge: VaultSessionBridge?
    /// True while the sidecar is behind memory.
    var sidecarNeedsWrite = false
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
    @Published var question: String = ""
    @Published var answer: String = ""
    @Published var answerLabel: String = ""
    @Published var asking: Bool = false
    @Published var findQuery: String = ""
    @Published var searchHits: [SearchHit] = []
    @Published var searchIndex = 0
    var sidebarBeforeSearch: SidebarMode?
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
    @Published var annotationRevision = 0 { didSet { refreshEchoes() } }
    /// Lines of this book that touch what the reader wrote somewhere else.
    var echoes: [NoteEcho] = []
    var echoRefresh: DispatchWorkItem?
    @Published var showMarginNotes = true
    var noteSaveTimer: Timer?
    var noteEdits = NoteEditBuffer()
    /// Bumps when an editor loses its note, so views drop it.
    @Published var noteEditGeneration = 0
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
    var bookText: BookText? { didSet { refreshEchoes() } }
    var bookTextTask: Task<BookText?, Never>?
    /// The sentence at the top of the page, for the shelf.
    var lastLine: String?
    /// When the reader last moved through the book. Opening it counts.
    var readAt = ISO8601Clock.string()
    var pdfPassword: String?
    var onDirty: (() -> Void)?
    var onPageChange: (() -> Void)?
    var onSyncNeeded: (() -> Void)?
    var onNoteEditEnded: (() -> Void)?
    var annotationObservers: [ObjectIdentifier: () -> Void] = [:]
    private struct WeakPresenter {
        weak var value: ReaderSessionPresenting?
    }
    private var presenters: [ObjectIdentifier: WeakPresenter] = [:]
    var pendingMarkReveal: ReadingPosition?
    weak var undoManager: UndoManager?
    /// True when `state.json` already existed. A first open fits the page width.
    let hasSavedViewState: Bool
    /// Saved (or synced) opening reading position to restore before normal scroll saves begin.
    var openingPosition: ReadingPosition?
    /// The device whose place the book opens at, until the reader has been told.
    var openedFrom: String?
    /// Stays true until the saved page and window frame have been applied, so layout cannot overwrite them.
    var viewRestorePending: Bool
    var navigation = NavigationHistory() {
        didSet { allPresenters().forEach { $0.presenterDidChangeHistory(for: self) } }
    }
    var markChord = MarkChord.idle
    var runner: CommandRunning = AppEnvironment.current.makeCommandRunner()
    var noteSuggestRunner: CommandRunning = AppEnvironment.current.makeCommandRunner()
    var studyRunner: CommandRunning = AppEnvironment.current.makeCommandRunner()
    var activeAskTask: Task<Void, Never>?
    var noteSuggestTask: Task<Void, Never>?
    var studyTask: Task<Void, Never>?
    var lastAnnotationHit: String?
    var settingsObserver: NSObjectProtocol?
    var toastTimer: Timer?
    var viewStateTimer: Timer?
    var isClosed = false
    let learning = LearningController()
    let globalObserver = UUID()
    let globalHub = GlobalMarkHub.shared

    var isPDF: Bool { bookKind == .pdf }
    var isEPUB: Bool { bookKind == .epub }
    var isMarkdown: Bool { bookKind == .markdown }
    var isArticle: Bool { bookKind.isArticle }
    var supportsSync: Bool { bookKind != .html && !ReaderSample.matches(bookURL) }
    var isWebDocument: Bool { !isPDF }
    /// False outside a vault, and while saving to the vault is paused. Edits then go to the sidecar.
    var writesToVault: Bool { usesVault && vaultEnabled }

    func applySyncedAnnotations(highlights: [HighlightEntry], notes: [NoteEntry], words: [WordEntry]) {
        package.highlights.highlights = highlights
        package.notes.notes = notes
        package.words.words = words
        revokeStaleNoteEdits()
        annotationRevision += 1
        publishAnnotationsChanged()
        objectWillChange.send()
        if writesToVault {
            vaultBridge?.scheduleVaultFlush(for: self)
        } else {
            markSidecarChanged()
        }
    }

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
        let state = open.package.state
        self.openingPosition = open.hasSavedViewState
            ? ReadingPosition(page: max(state.page, 1), scrollY: state.scrollY, zoom: nil)
            : nil
        self.viewRestorePending = open.hasSavedViewState
        // A new book starts at the page. Keep stored choices and the shared
        // sidecar defaults intact, including those from another device.
        self.sidebar = open.hasSavedViewState ? state.sidebar : .hidden
        self.panelVisible = open.hasSavedViewState && state.panelVisible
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
        if !open.hasSavedViewState {
            package.state.sidebar = .hidden
            package.state.panelVisible = false
        }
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
        case .html: loadedDocument = .html
        }
        prepareBookText()
        learning.attach(to: self)
    }

    deinit {
        learning.cancelAll()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        globalHub.unobserve(globalObserver)
        echoRefresh?.cancel()
        toastTimer?.invalidate()
        viewStateTimer?.invalidate()
        noteSaveTimer?.invalidate()
        activeAskTask?.cancel()
        noteSuggestTask?.cancel()
        studyTask?.cancel()
        bookTextTask?.cancel()
        runner.cancel()
        noteSuggestRunner.cancel()
        studyRunner.cancel()
    }

    /// Each pane registers itself. A new highlight then repaints every view of this book.
    func watchAnnotations(_ owner: AnyObject, perform update: @escaping () -> Void) {
        annotationObservers[ObjectIdentifier(owner)] = update
    }

    func unwatchAnnotations(_ owner: AnyObject) {
        annotationObservers.removeValue(forKey: ObjectIdentifier(owner))
    }

    func publishAnnotationsChanged() {
        for update in annotationObservers.values {
            update()
        }
    }

    func attachPresenter(_ presenter: ReaderSessionPresenting) {
        presenters[ObjectIdentifier(presenter)] = WeakPresenter(value: presenter)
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

    /// The sentence at the top of the page now, or when the book was last on screen.
    func lineInView() -> String? { allPresenters().lazy.compactMap { $0.presenterLineInView(for: self) }.first ?? lastLine }
    func presentToast(_ text: String?) { activePresenter()?.presenterPresentToast(text, for: self) }
    func presentNote(_ id: String) { activePresenter()?.presenterPresentNote(id, for: self) }
    func lookUp() { activePresenter()?.presenterLookUp(for: self) }
    func revealInObsidian(id: String?) { activePresenter()?.presenterRevealInObsidian(id: id, for: self) }
    func readFromSelection() { activePresenter()?.presenterReadFromSelection(for: self) }
    func applyChrome() { activePresenter()?.presenterApplyChrome(for: self) }

    func dismissNoteEditorsInPresenters(_ tokens: [NoteEditToken]) {
        for presenter in allPresenters() {
            presenter.presenterDismissNoteEditors(tokens, for: self)
        }
    }

    func captureSelection(_ done: @escaping () -> Void) {
        if let presenter = activePresenter() {
            presenter.presenterCaptureSelection(for: self, done: done)
        } else {
            done()
        }
    }

    func notifyPresentersPageChanged() {
        for presenter in allPresenters() {
            presenter.presenterDidChangePage(for: self)
        }
    }

    /// The stored location of the current section in a web document.
    func currentLocation() -> String? {
        if isArticle {
            return articleAnchor(at: min(max(page - 1, 0), pageCount - 1))?.rawValue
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
        // Articles supply their own text. HTML is indexed once WebKit has parsed it.
        if isArticle {
            guard bookText != nil else { return }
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
