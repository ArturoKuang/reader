import AppKit
import PDFKit
import ReaderCore
import ReaderSync

extension ReaderSession {
    func dismissNotice() {
        notice = nil
        offerMoveTo = nil
    }

    func acceptMove() {
        guard let destination = offerMoveTo else { return }
        do {
            try LibraryIndexRepository.shared.mutate { index, fs in
                try SidecarStore.acceptMove(from: directory, to: destination, bookPath: bookURL.path, fingerprint: fingerprint, index: &index, fs: fs)
            }
            directory = destination
            placement = .sibling
            lastSidecarDiskSnapshot = SidecarDiskSnapshot.capture(directory: directory, fs: AppEnvironment.current.fs)
            offerMoveTo = nil
            notice = "Moved the notes next to this book."
        } catch {
            notice = error.localizedDescription
        }
    }

    func reanchor() {
        let corpus: TextCorpus
        if let model = markdown {
            corpus = model.textCorpus()
        } else if bookKind == .html, let bookText {
            corpus = TextCorpus(slices: bookText.pages.enumerated().map { index, page in
                TextSlice(section: page.section, text: page.text, markdownSection: index, anchorID: articleAnchor(at: index)?.anchorID)
            })
        } else if let bookText {
            corpus = bookText.corpus()
        } else {
            return
        }
        let report = Reanchorer.apply(package: &package, corpus: corpus)
        needsReanchor = false
        if report.unresolvedIDs.isEmpty {
            notice = "Re-anchored every note, highlight, word, and mark."
        } else {
            notice = "Couldn't place \(report.unresolvedIDs.count) \(report.unresolvedIDs.count == 1 ? "entry" : "entries"). They are listed as needing a new anchor."
        }
        dirty()
        objectWillChange.send()
    }

    func persistSidecar() throws {
        captureState()
        package.notes.frontMatter.fingerprint = fingerprint
        package.words.frontMatter = package.notes.frontMatter.withKind("words")
        package.highlights.frontMatter = package.notes.frontMatter.withKind("highlights")
        package.marks.frontMatter = package.notes.frontMatter.withKind("marks")
        let env = AppEnvironment.current
        let fs = env.fs
        let support = env.ensureDirectory(env.paths.support)
        do {
            try writeSidecar(fs: fs)
        } catch {
            // A vault book's folder may refuse a sidecar; Application Support always takes one.
            guard usesVault, placement == .sibling else { throw error }
            let digest = fingerprint.hasPrefix("sha256:") ? String(fingerprint.dropFirst(7)) : SHA256.hex(bookData)
            directory = Paths.join(Paths.join(support, "Sidecars"), digest + ".reader")
            placement = .applicationSupport
            lastSidecarDiskSnapshot = SidecarDiskSnapshot.capture(directory: directory, fs: fs)
            try writeSidecar(fs: fs)
        }
        globalHub.publish(globalMarks, source: globalObserver, applicationSupport: support, fs: fs)
        sidecarNeedsWrite = false
    }

    /// Vault books have no sidecar. Local marks live under Application Support, next to the global file.
    func persistVaultMarks() {
        let env = AppEnvironment.current
        let fs = env.fs
        let support = env.ensureDirectory(env.paths.support)
        try? BookMarks.save(
            package.marks.marks,
            applicationSupport: support,
            fingerprint: fingerprint,
            document: bookURL.lastPathComponent,
            fs: fs
        )
        globalHub.publish(globalMarks, source: globalObserver, applicationSupport: support, fs: fs)
    }

    private func writeSidecar(fs: FileSystem) throws {
        let localPruned = package.pruningBlankNotes()
        let result = try SidecarMerge.saveMergingExternal(
            directory: directory,
            base: lastSyncedSidecarPackage,
            baseSnapshot: lastSidecarDiskSnapshot,
            local: localPruned,
            fs: fs
        )
        lastSyncedSidecarPackage = result.savedPackage
        lastSidecarDiskSnapshot = result.diskSnapshot
        if result.merge.didMergeExternalChanges {
            let savedNoteIDs = Set(result.savedPackage.notes.notes.map(\.id))
            let blankDrafts = package.notes.notes.filter {
                $0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !savedNoteIDs.contains($0.id)
            }
            var updated = result.savedPackage
            if !blankDrafts.isEmpty {
                updated.notes.notes.append(contentsOf: blankDrafts)
            }
            package = updated
            annotationRevision += 1
            publishAnnotationsChanged()
            onSyncNeeded?()
            objectWillChange.send()
            let mergeMessage: String
            if result.merge.conflictCount > 0 {
                let count = result.merge.conflictCount
                mergeMessage = "Merged outside edits to the notes package and kept both copies of \(count) conflicting \(count == 1 ? "entry" : "entries")."
            } else {
                mergeMessage = "Merged outside edits into the notes package."
            }
            notice = [mergeMessage, result.savedPackage.warningSummary].compactMap { $0 }.joined(separator: " ")
        } else if let warning = result.savedPackage.warningSummary, notice == nil {
            notice = warning
        }
        if usesVault {
            var state = vaultBridge?.fallbackState() ?? PausedVaultState(authoritative: true)
            state.authoritative = true
            try state.save(directory: directory, fs: fs)
        }
    }

    /// The sidecar now has to hold what is in memory.
    func markSidecarChanged() {
        sidecarNeedsWrite = true
        onDirty?()
    }

    /// ⌘S and autosave. Open note editors stay open.
    func saveNow() throws {
        let docPath = bookURL.path
        flushNoteBodies()
        learning.saveState()
        if writesToVault {
            try vaultBridge?.flushVaultNow(for: self, force: true)
        } else {
            try persistSidecar()
        }
        let storageMode = writesToVault ? "vault" : placement.rawValue
        ReaderSignals.emit(
            ReaderSignals.sidecarSaved,
            object: self,
            document: docPath,
            info: [
                "storage": storageMode,
                "directory": writesToVault ? (bookFolder ?? directory) : directory,
            ]
        )
    }

    /// Close and quit: finishes every note edit and writes before returning.
    func flushAllPendingEdits() {
        endAllNoteEdits()
        saveViewNow()
        learning.recordClose()
        do {
            if writesToVault {
                try vaultBridge?.flushVaultNow(for: self, force: false)
            } else if sidecarNeedsWrite {
                try persistSidecar()
            }
        } catch {
            notice = error.localizedDescription
            // The vault refused the write. The next open picks these edits up from the sidecar.
            if writesToVault {
                do { try persistSidecar() } catch { NSLog("Reader could not save notes: %@", error.localizedDescription) }
            }
        }
    }

    func setOpeningPosition(_ position: ReadingPosition) {
        openingPosition = position
        viewRestorePending = true
        if let page = position.page {
            let clamped = max(page, 1)
            self.page = clamped
            package.state.page = clamped
        }
        package.state.scrollY = position.scrollY
    }

    func finishViewRestore() {
        guard viewRestorePending else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.viewRestorePending = false
            // Only now is there a window to say it in.
            if let device = self.openedFrom { self.showToast("Opened where you left off on \(device)", seconds: 3) }
            self.openedFrom = nil
        }
    }

    func finishViewRestoreNow() {
        viewRestorePending = false
    }

    func saveViewQuietly() {
        guard !viewRestorePending, !isClosed else { return }
        captureState()
        if usesVault {
            vaultBridge?.saveVaultState(for: self)
            return
        }
        guard let result = try? SidecarMerge.saveStateMergingExternal(
            directory: directory,
            baseState: lastSyncedSidecarPackage.state,
            baseDigest: lastSidecarDiskSnapshot.digests[.state],
            localState: package.state,
            fs: AppEnvironment.current.fs
        ) else {
            return
        }
        lastSidecarDiskSnapshot.digests[.state] = result.stateDigest
        lastSyncedSidecarPackage.state = result.savedState
        if result.didMergeExternalChanges {
            let rotationsChanged = package.state.rotations != result.savedState.rotations
            package.state.bookmarks = result.savedState.bookmarks
            package.state.rotations = result.savedState.rotations
            if rotationsChanged {
                applyRotations()
                publishAnnotationsChanged()
            }
            objectWillChange.send()
        }
    }

    /// Writes view state shortly after zoom, scroll, page, or frame changes.
    func scheduleViewStateSave() {
        guard !isClosed else { return }
        let arm = { [weak self] in
            guard let self, !self.isClosed else { return }
            self.viewStateTimer?.invalidate()
            let timer = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
                self?.saveViewQuietly()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.viewStateTimer = timer
        }
        if Thread.isMainThread {
            arm()
        } else {
            DispatchQueue.main.async(execute: arm)
        }
    }

    func cancelPendingViewStateSave() {
        viewStateTimer?.invalidate()
        viewStateTimer = nil
    }

    /// Marks the session closed after document teardown so late timers or async callbacks
    /// cannot recreate sidecar state files after the document has closed.
    func markClosed() {
        isClosed = true
        viewStateTimer?.invalidate()
        viewStateTimer = nil
        noteSaveTimer?.invalidate()
        noteSaveTimer = nil
        toastTimer?.invalidate()
        toastTimer = nil
    }

    func saveViewNow() {
        viewStateTimer?.invalidate()
        viewStateTimer = nil
        saveViewQuietly()
    }

    func noteWindowFrame(x: Double, y: Double, width: Double, height: Double) {
        guard !viewRestorePending else { return }
        guard width > 320, height > 240 else { return }
        package.state.windowFrame = StoredWindowFrame(x: x, y: y, width: width, height: height)
        scheduleViewStateSave()
    }

    func setSidebar(_ mode: SidebarMode) {
        sidebar = mode
        package.state.sidebar = mode
        saveViewQuietly()
    }

    func setContinuous(_ value: Bool) {
        continuous = value
        package.state.continuous = value
        saveViewQuietly()
    }

    func setTwoPages(_ value: Bool) {
        twoPages = value
        package.state.twoPages = value
        saveViewQuietly()
    }

    func togglePanel() {
        panelVisible.toggle()
        package.state.panelVisible = panelVisible
        saveViewQuietly()
    }

    func show(tab: PanelTab, forceOpen: Bool = false) {
        let opens = UserDefaults.standard.bool(forKey: "reader.openInspector")
        guard forceOpen || panelVisible || opens else { return }
        panelVisible = true
        panelTab = tab
        package.state.panelVisible = true
        package.state.panelTab = tab
        saveViewQuietly()
        applyChrome()
    }

    func updatePage(_ page: Int, count: Int, section: String?) {
        let nextSection = (section?.isEmpty == false) ? section! : sectionTitle
        let changed = self.page != page || self.pageCount != count || self.sectionTitle != nextSection
        if changed {
            if self.page != page { self.page = page }
            if self.pageCount != count { self.pageCount = count }
            if self.sectionTitle != nextSection { self.sectionTitle = nextSection }
            onPageChange?()
            notifyPresentersPageChanged()
        } else if pendingReaderLink != nil || pendingAnchor != nil {
            notifyPresentersPageChanged()
        }
    }

    /// Where the reader is, for their other devices. How far that is through an EPUB or an article is not known
    /// until its text has been read.
    var placeRead: PlaceRead {
        let line = lineInView(), scroll = package.state.scrollY ?? 0
        return PlaceRead(
            read: readAt, line: line, section: placeName,
            before: isPDF ? nil : line.flatMap { bookText?.lead(of: $0, page: page, scroll: scroll) },
            fraction: isPDF ? Double(page) / Double(max(pageCount, 1)) : bookText?.fraction(page: page, scroll: scroll)
        )
    }

    func rememberZoom(_ scale: Double, fit: FitMode) {
        guard !viewRestorePending else { return }
        guard scale.isFinite, scale > 0.05 else { return }
        zoom = scale
        fitMode = fit
        package.state.zoom = scale
        package.state.fitMode = fit
        scheduleViewStateSave()
    }

    func rememberScroll(_ position: ReadingPosition) {
        guard !viewRestorePending else { return }
        let last = package.state
        if position.page ?? last.page != last.page || abs((position.scrollY ?? 0) - (last.scrollY ?? 0)) > 0.001 { readAt = ISO8601Clock.string() }
        package.state.scrollY = position.scrollY
        if let page = position.page {
            package.state.page = page
            if self.page != page {
                self.page = page
            }
        }
        scheduleViewStateSave()
    }

    func addBookmark() { toggleBookmark() }

    func toggleBookmark() {
        let title = sectionTitle.isEmpty ? "Page \(page)" : sectionTitle
        let pageNumber = isPDF ? page : nil
        let cfi = isPDF ? nil : currentLocation()
        let before = package.state.bookmarks
        let added = BookmarkEdit.toggle(page: pageNumber, cfi: cfi, title: title, section: sectionTitle, id: IDs.make("b"), bookmarks: &package.state.bookmarks)
        undoManager?.registerUndo(withTarget: self) { session in
            session.package.state.bookmarks = before
            session.dirty()
        }
        undoManager?.setActionName(added == nil ? "Remove Bookmark" : "Add Bookmark")
        dirty()
    }

    func bookmarkExistsForCurrentPosition() -> Bool {
        let pageNumber = isPDF ? page : nil
        let cfi = isPDF ? nil : currentLocation()
        return package.state.bookmarks.contains { BookmarkEdit.matches($0, page: pageNumber, cfi: cfi) }
    }

    func renameBookmark(id: String, title: String) {
        guard let index = package.state.bookmarks.firstIndex(where: { $0.id == id }) else { return }
        let previous = package.state.bookmarks[index].title
        package.state.bookmarks[index].title = title
        undoManager?.registerUndo(withTarget: self) { session in
            session.renameBookmark(id: id, title: previous)
        }
        undoManager?.setActionName("Rename Bookmark")
        dirty()
    }

    func removeBookmark(id: String) {
        package.state.bookmarks.removeAll { $0.id == id }
        dirty()
    }

    func rotate(clockwise: Bool) {
        guard isPDF, let document = pdfDocument, let pdfPage = document.page(at: page - 1) else { return }
        let delta = clockwise ? 90 : -90
        let next = (pdfPage.rotation + delta + 360) % 360
        pdfPage.rotation = next
        package.state.rotations[String(page)] = next
        dirty()
        publishAnnotationsChanged()
    }

    func unlockPDF(password: String) -> Bool {
        guard isPDF, let document = pdfDocument else { return false }
        if !document.isLocked { return true }
        guard document.unlock(withPassword: password) else { return false }
        pdfPassword = password
        pageCount = document.pageCount
        outline = Self.outline(of: document)
        applyRotations()
        prepareBookText()
        onPageChange?()
        objectWillChange.send()
        return true
    }

    func applyRotations() {
        guard let document = pdfDocument else { return }
        for (key, rotation) in package.state.rotations {
            guard let number = Int(key), let pdfPage = document.page(at: number - 1) else { continue }
            pdfPage.rotation = rotation
        }
    }

    func showToast(_ text: String, seconds: TimeInterval = 1.2) {
        let present = {
            self.toast = text
            self.presentToast(text)
            self.toastTimer?.invalidate()
            let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
                self?.toast = nil
                self?.presentToast(nil)
            }
            RunLoop.main.add(timer, forMode: .common)
            self.toastTimer = timer
        }
        if Thread.isMainThread {
            present()
        } else {
            DispatchQueue.main.async(execute: present)
        }
    }

    func dirty() {
        captureState()
        if writesToVault {
            persistVaultMarks()
            vaultBridge?.scheduleVaultFlush(for: self)
        } else {
            let env = AppEnvironment.current
            globalHub.publish(globalMarks, source: globalObserver, applicationSupport: env.ensureDirectory(env.paths.support), fs: env.fs)
            markSidecarChanged()
        }
        onSyncNeeded?()
        objectWillChange.send()
    }

    func captureState() {
        package.state.page = page
        package.state.zoom = zoom
        package.state.fitMode = fitMode
        package.state.continuous = continuous
        package.state.twoPages = twoPages
        package.state.sidebar = sidebar
        package.state.panelVisible = panelVisible
        package.state.panelTab = panelTab
        package.state.showMarginNotes = showMarginNotes
    }

    /// Re-anchors annotations to the new text and records the new fingerprint.
    func adoptEditedMarkdown() {
        guard let model = markdown else { return }
        flushNoteBodies()
        let hasAnnotations = !highlights.isEmpty || !notes.isEmpty || !words.isEmpty || !marks.isEmpty
        if hasAnnotations {
            // Entries whose quote is gone keep their old anchor.
            _ = Reanchorer.apply(package: &package, corpus: model.textCorpus())
            needsReanchor = false
        }
        captureState()
        do {
            try LibraryIndexRepository.shared.mutate { index, fs in
                try SidecarStore.adoptEditedBook(
                    package: &package, directory: nil, bookPath: bookURL.path,
                    fingerprint: fingerprint, index: &index, fs: fs
                )
            }
            if writesToVault {
                if hasAnnotations { vaultBridge?.relocateVaultNotes(for: self) }
            } else if !usesVault || hasAnnotations {
                try persistSidecar()
            }
        } catch {
            notice = error.localizedDescription
        }
        if hasAnnotations {
            revokeStaleNoteEdits()
            annotationRevision += 1
            publishAnnotationsChanged()
            objectWillChange.send()
        }
    }
}
