import AppKit
import PDFKit
import ReaderCore

final class ReaderDocument: NSDocument {
    var session: ReaderSession?
    private var vault: VaultCoordinator?
    private var bookData = Data()
    private static var pendingVaultNotice: String?
    /// Per-URL reference count while a book is being opened into an existing pane,
    /// so it does not also create its own standalone window.
    private static var pendingPaneOpens: [String: Int] = [:]
    private var registeredWithSync = false
    private static var queuedLinks: [String: ReaderLink] = [:]

    /// Opens a document for hosting inside an existing window's split pane without
    /// spawning a standalone window, while still registering its session with sync.
    static func openForPane(url: URL, completion: @escaping (ReaderDocument?) -> Void) {
        let pathKey = key(url.path)
        pendingPaneOpens[pathKey, default: 0] += 1
        NSDocumentController.shared.openDocument(withContentsOf: url, display: false) { document, _, _ in
            if let remaining = pendingPaneOpens[pathKey] {
                if remaining <= 1 {
                    pendingPaneOpens.removeValue(forKey: pathKey)
                } else {
                    pendingPaneOpens[pathKey] = remaining - 1
                }
            }
            guard let reader = document as? ReaderDocument else {
                completion(nil)
                return
            }
            reader.registerWithSyncIfNeeded()
            completion(reader)
        }
    }

    private static func consumePendingPaneOpen(for url: URL?) -> Bool {
        guard let url else { return false }
        let pathKey = key(url.path)
        guard let count = pendingPaneOpens[pathKey], count > 0 else { return false }
        if count <= 1 {
            pendingPaneOpens.removeValue(forKey: pathKey)
        } else {
            pendingPaneOpens[pathKey] = count - 1
        }
        return true
    }

    /// Holds a deep link until `read` builds the session, so the first layout can land on it.
    static func queue(_ link: ReaderLink) {
        queuedLinks[key(link.path)] = link
    }

    static func takeQueuedLink(for path: String) -> ReaderLink? {
        queuedLinks.removeValue(forKey: key(path))
    }

    private static func key(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    override class var autosavesInPlace: Bool { true }
    override class var preservesVersions: Bool { false }

    override func read(from url: URL, ofType typeName: String) throws {
        let openStartNs = ReaderSignalClock.continuousNanoseconds()
        let opened = try Self.resolveBook(url)
        try Self.validateBook(data: opened.data, kind: opened.kind)
        bookData = opened.data
        fileURL = opened.url
        switch opened.kind {
        case .pdf: fileType = "com.adobe.pdf"
        case .epub: fileType = "org.idpf.epub-container"
        case .markdown: fileType = "net.daringfireball.markdown"
        }
        let env = AppEnvironment.current
        let fs = env.fs
        let support = env.ensureDirectory(env.paths.support)
        var index = LibraryIndex.load(from: env.paths.indexFile, fs: fs)
        let linked = index.documents.first { $0.bookPath == opened.url.path }?.vaultBookFolder
        let unlinked = UserDefaults.standard.stringArray(forKey: "reader.unlinkedVaults")?.contains(opened.url.path) == true
        let openedVault: (coordinator: VaultCoordinator?, notice: String?) = unlinked ? (nil, nil) : VaultCoordinator.make(bookPath: opened.url.path, linkedFolder: linked)
        if let notice = openedVault.notice {
            // Applied once the session exists on the sidecar path below.
            Self.pendingVaultNotice = notice
        }
        let digest = SHA256.hex(opened.data)
        let fingerprint = "sha256:" + digest
        let bookTextCachePath = BookTextCache.path(caches: env.paths.caches, fingerprint: fingerprint)
        let hasBookTextCache = fs.exists(bookTextCachePath)
        var sessionCreated = false
        defer {
            if !sessionCreated {
                AppMetrics.shared.cancelOpen(document: opened.url.path)
            }
        }
        if let coordinator = openedVault.coordinator {
            Self.pendingVaultNotice = nil
            let hasState = fs.exists(Paths.join(coordinator.location.bookFolder, ".reader-state.json"))
            let pdfID = opened.kind == .pdf ? PDFIdentity.scan(opened.data) : nil
            let epubID: String? = opened.kind == .epub ? (try? EPUBBook(data: opened.data).identifier) : nil
            let identity = FrontMatter(kind: "notes", document: opened.url.lastPathComponent, fingerprint: fingerprint, pdfID: pdfID, epubID: epubID)
            // Where notes go while saving to the vault is off. Nothing is created until then.
            let sidecar = SidecarStore.fallbackLocation(bookPath: opened.url.path, bookData: opened.data, applicationSupport: support, fs: fs, digest: digest)
            let result = OpenResult(package: SidecarPackage.empty(identity: identity), directory: sidecar.directory, placement: sidecar.placement, hasSavedViewState: hasState)
            AppMetrics.shared.beginOpen(
                document: opened.url.path,
                fingerprint: fingerprint,
                kind: opened.kind.rawValue,
                cacheExists: hasBookTextCache,
                startNs: openStartNs
            )
            let session = ReaderSession(bookURL: opened.url, bookData: opened.data, fingerprint: fingerprint, open: result)
            sessionCreated = true
            if hasState {
                session.package.state = VaultBookSettings.load(bookFolder: coordinator.location.bookFolder, fs: fs).view
                session.fitMode = session.package.state.fitMode
                session.zoom = session.package.state.zoom
                session.page = max(session.package.state.page, 1)
            }
            wire(session)
            coordinator.attach(session)
            let storedMarks = BookMarks.load(applicationSupport: support, fingerprint: identity.fingerprint, fs: fs)
            if !storedMarks.isEmpty {
                session.package.marks.marks = storedMarks
            }
            if let pending = MarkOpenQueue.take(path: opened.url.path) {
                session.pendingMarkReveal = pending
                if let page = pending.page {
                    session.page = max(page, 1)
                    session.package.state.page = session.page
                }
                if let scroll = pending.scrollY { session.package.state.scrollY = scroll }
            }
            if let link = Self.takeQueuedLink(for: opened.url.path) {
                session.pendingReaderLink = link
            }
            SidecarStore.noteVaultBook(
                bookPath: opened.url.path,
                directory: coordinator.location.bookFolder,
                title: opened.url.deletingPathExtension().lastPathComponent,
                fingerprint: identity.fingerprint,
                pdfID: pdfID,
                epubID: epubID,
                index: &index,
                now: ISO8601Clock.string()
            )
            try? index.save(to: env.paths.indexFile, fs: fs)
            self.vault = coordinator
            self.session = session
            ReaderSignals.emit(
                ReaderSignals.documentOpened,
                object: self,
                document: opened.url.path,
                info: [
                    "kind": session.bookKind.rawValue,
                    "storage": "vault",
                    "fingerprint": fingerprint,
                ]
            )
            DispatchQueue.main.async { [weak self] in self?.refreshSubtitle() }
            return
        }
        let result = try SidecarStore.open(
            bookPath: opened.url.path,
            bookData: opened.data,
            title: opened.url.deletingPathExtension().lastPathComponent,
            index: &index,
            applicationSupport: support,
            fs: fs
        )
        try index.save(to: env.paths.indexFile, fs: fs)
        AppMetrics.shared.beginOpen(
            document: opened.url.path,
            fingerprint: fingerprint,
            kind: opened.kind.rawValue,
            cacheExists: hasBookTextCache,
            startNs: openStartNs
        )
        let session = ReaderSession(bookURL: opened.url, bookData: opened.data, fingerprint: fingerprint, open: result)
        sessionCreated = true
        if let pending = MarkOpenQueue.take(path: opened.url.path) {
            session.pendingMarkReveal = pending
            if let page = pending.page {
                session.page = max(page, 1)
                session.package.state.page = session.page
            }
            if let scroll = pending.scrollY { session.package.state.scrollY = scroll }
        }
        if let link = Self.takeQueuedLink(for: opened.url.path) {
            session.pendingReaderLink = link
        }
        if let notice = Self.pendingVaultNotice {
            session.notice = notice
            Self.pendingVaultNotice = nil
        }
        wire(session)
        self.session = session
        ReaderSignals.emit(
            ReaderSignals.documentOpened,
            object: self,
            document: opened.url.path,
            info: [
                "kind": session.bookKind.rawValue,
                "storage": result.placement.rawValue,
                "fingerprint": fingerprint,
            ]
        )
        DispatchQueue.main.async { [weak self] in self?.refreshSubtitle() }
    }

    private func wire(_ session: ReaderSession) {
        session.onDirty = { [weak self] in
            // Set the page subtitle first, then mark edited. AppKit appends " — Edited"
            // itself; including it here shows the suffix twice.
            self?.refreshSubtitle()
            self?.updateChangeCount(.changeDone)
        }
        session.onPageChange = { [weak self] in
            self?.refreshSubtitle()
        }
    }

    func registerWithSyncIfNeeded() {
        guard !registeredWithSync, let session else { return }
        registeredWithSync = true
        if AppEnvironment.current.sync != .disabled {
            Task { @MainActor in
                SyncController.shared.register(session)
                SyncController.shared.applyOpeningPosition(to: session)
            }
        }
    }

    override func makeWindowControllers() {
        registerWithSyncIfNeeded()
        if Self.consumePendingPaneOpen(for: fileURL ?? session?.bookURL) { return }
        guard let session else { return }
        session.undoManager = undoManager
        let controller = ReaderWindowController(session: session)
        addWindowController(controller)
        session.undoManager = undoManager
        controller.attachHostDocument()
        refreshSubtitle()
    }

    override func close() {
        if let session, AppEnvironment.current.sync != .disabled {
            Task { @MainActor in
                SyncController.shared.unregister(session)
            }
        }
        super.close()
        session?.markClosed()
    }

    static func openMark(path: String, position: ReadingPosition) {
        MarkOpenQueue.store(path: path, position: position)
        NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { document, _, _ in
            (document as? ReaderDocument)?.revealMark(position)
        }
    }

    func revealMark(_ position: ReadingPosition) {
        session?.pendingMarkReveal = position
        if let page = position.page {
            session?.page = max(page, 1)
            session?.package.state.page = session?.page ?? 1
        }
        if let scroll = position.scrollY {
            session?.package.state.scrollY = scroll
        }
        if let controller = windowControllers.first as? ReaderWindowController {
            controller.reveal(position)
        }
    }

    override func save(_ sender: Any?) {
        if let docPath = session?.bookURL.path {
            AppMetrics.shared.begin(.save, key: docPath, document: docPath)
        }
        // Avoid NSDocument's performActivityWithSynchronousWaiting path.
        // If an earlier activity is stuck (historically a modal "Save to Vault"
        // alert during windowDidBecomeKey), that wait freezes the main thread
        // at 0% CPU with no recovery.
        for controller in windowControllers {
            controller.window?.endEditing(for: nil)
        }
        persistSidecarOrVault(clearEdited: true) { [weak self] error in
            if let error {
                self?.presentError(error)
            }
        }
    }

    /// Scrolls to a `reader://` link in this already open book.
    func reveal(_ link: ReaderLink) {
        _ = Self.takeQueuedLink(for: link.path)
        guard let session else {
            Self.queue(link)
            return
        }
        session.pendingReaderLink = link
        let controllers = windowControllers.compactMap { $0 as? ReaderWindowController }
        if controllers.isEmpty { return }
        for controller in controllers {
            controller.applyPendingLink()
        }
    }

    /// Quitting does not always close windows first.
    func flushForTermination() {
        let controllers = windowControllers.compactMap { $0 as? ReaderWindowController }
        if controllers.isEmpty {
            session?.flushAllPendingEdits()
        } else {
            controllers.forEach { $0.flushPendingEdits() }
        }
    }

    /// Autosave writes the vault or the sidecar. The book file is never replaced.
    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, completionHandler: @escaping (Error?) -> Void) {
        // May be invoked off the main thread during autosave. AppKit work and
        // the completion handler must run on the main thread. If we are already
        // on the main thread, complete synchronously — dispatching async here
        // deadlocks performActivityWithSynchronousWaiting.
        let clearEdited = saveOperation != .saveToOperation
        let finish: (Error?) -> Void = { error in
            completionHandler(error)
        }
        if Thread.isMainThread {
            persistSidecarOrVault(clearEdited: clearEdited, completion: finish)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.persistSidecarOrVault(clearEdited: clearEdited, completion: finish) ?? finish(nil)
            }
        }
    }

    private func persistSidecarOrVault(clearEdited: Bool, completion: @escaping (Error?) -> Void) {
        if session?.usesVault == true {
            session?.persistVaultMarks()
        }
        do {
            try session?.saveNow()
            // This path replaces NSDocument's save, which is what normally
            // clears the edited flag. Without this, " — Edited" stays after ⌘S.
            if clearEdited {
                updateChangeCount(.changeCleared)
            }
            completion(nil)
        } catch {
            completion(error)
        }
    }

    override func write(to url: URL, ofType typeName: String) throws {
        try session?.saveNow()
    }

    override func data(ofType typeName: String) throws -> Data {
        bookData
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        refreshSubtitle()
    }

    /// Writes the sidecar, then closes the document. Used when the last pane of this book goes away.
    func saveForPaneClose() {
        let url = fileURL ?? session?.bookURL
        let finish: (Error?) -> Void = { [weak self] error in
            guard let self else { return }
            if error != nil { try? self.session?.persistSidecar() }
            if !self.isShownInAWindow() { self.close() }
        }
        guard let url else {
            finish(nil)
            return
        }
        save(to: url, ofType: fileType ?? "com.adobe.pdf", for: .autosaveInPlaceOperation, completionHandler: finish)
    }

    private func isShownInAWindow() -> Bool {
        guard let session else { return !windowControllers.isEmpty }
        for case let reader as ReaderDocument in NSDocumentController.shared.documents {
            for controller in reader.windowControllers {
                if (controller as? ReaderWindowController)?.shows(session) == true { return true }
            }
        }
        return false
    }

    /// Page or section text only. AppKit appends " — Edited" while the document
    /// is dirty and removes it when the change count is cleared.
    func refreshSubtitle() {
        guard let session else { return }
        let active = windowControllers.compactMap { controller -> NSWindow? in
            guard let reader = controller as? ReaderWindowController, reader.session === session else { return nil }
            return controller.window
        }
        let windows = active.isEmpty ? windowControllers.compactMap(\.window) : active
        for window in windows {
            if session.isPDF {
                window.subtitle = "Page \(session.page) of \(max(session.pageCount, 1))"
            } else {
                window.subtitle = session.sectionTitle.isEmpty ? (session.isMarkdown ? "Markdown" : "EPUB") : session.sectionTitle
            }
            window.title = session.bookURL.deletingPathExtension().lastPathComponent
        }
    }

    /// The Markdown file was edited elsewhere; adopt the new bytes and date.
    func bookDidChange(_ data: Data) {
        bookData = data
        if let fileURL {
            fileModificationDate = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
        }
    }

    private static func resolveBook(_ url: URL) throws -> (url: URL, data: Data, kind: BookKind) {
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if isDirectory.boolValue || url.pathExtension == "reader" {
            let siblingPDF = url.deletingPathExtension().appendingPathExtension("pdf")
            let siblingEPUB = url.deletingPathExtension().appendingPathExtension("epub")
            if FileManager.default.fileExists(atPath: siblingPDF.path) {
                return (siblingPDF, try Data(contentsOf: siblingPDF), .pdf)
            }
            if FileManager.default.fileExists(atPath: siblingEPUB.path) {
                return (siblingEPUB, try Data(contentsOf: siblingEPUB), .epub)
            }
            for pathExtension in ["md", "markdown", "mdown"] {
                let sibling = url.deletingPathExtension().appendingPathExtension(pathExtension)
                if FileManager.default.fileExists(atPath: sibling.path) {
                    return (sibling, try Data(contentsOf: sibling), .markdown)
                }
            }
            let env = AppEnvironment.current
            let index = LibraryIndex.load(from: env.paths.indexFile, fs: env.fs)
            if let entry = index.documents.first(where: { $0.sidecarPath == url.path }),
               FileManager.default.fileExists(atPath: entry.bookPath) {
                let book = URL(fileURLWithPath: entry.bookPath)
                let kind = BookKind.from(path: book.path) ?? .pdf
                return (book, try Data(contentsOf: book), kind)
            }
            throw ReaderFailure("This notes package has no book next to it.")
        }
        let data = try Data(contentsOf: url)
        let kind = BookKind.from(path: url.path) ?? .pdf
        return (url, data, kind)
    }

    private static func validateBook(data: Data, kind: BookKind) throws {
        switch kind {
        case .pdf:
            guard let document = PDFDocument(data: data), document.pageCount > 0 || document.isLocked else {
                throw ReaderFailure("Couldn't read this PDF.")
            }
        case .epub:
            _ = try EPUBBook(data: data)
        case .markdown:
            guard String(data: data, encoding: .utf8) != nil else {
                throw ReaderFailure("Couldn't read this Markdown file: invalid UTF-8 encoding.")
            }
        }
    }
}
