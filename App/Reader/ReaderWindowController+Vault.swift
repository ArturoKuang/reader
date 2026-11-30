import AppKit
import ReaderCore
import SwiftUI

extension ReaderWindowController {
    @objc func revealInObsidian(_ sender: Any?) { revealObsidian(id: nil) }

    func revealObsidian(id: String?) {
        guard let session, session.usesVault, let vault = session.vaultName, let root = session.vaultRoot, let folder = session.bookFolder else { return }
        if session.vaultEnabled {
            session.onVaultSave?()
        }
        let fs = AppEnvironment.current.fs
        let notesDir = Paths.join(folder, session.vaultNotesFolder.isEmpty ? "notes" : session.vaultNotesFolder)
        let item = id.flatMap { value in session.annotations.first { $0.id == value || $0.highlight?.id == value || $0.note?.id == value } }
        let blockID = item?.id ?? id

        var targetRelativeFile: String?
        if let blockID, !blockID.isEmpty, let names = try? fs.list(notesDir) {
            for name in names.sorted() where name.hasSuffix(".md") {
                let candidatePath = Paths.join(notesDir, name)
                if let text = try? fs.readString(candidatePath),
                   (text.contains("id=\(blockID)") || text.contains("^\(blockID)")) {
                    targetRelativeFile = ObsidianLink.displayPath(vaultRoot: root, absolute: candidatePath)
                    break
                }
            }
        }

        if targetRelativeFile == nil {
            let sectionText = item?.section ?? session.selection?.section ?? session.sectionTitle
            let chapter = ChapterFiles.number(in: sectionText)
            let bookTitle = session.bookURL.deletingPathExtension().lastPathComponent
            let computed = ObsidianLink.noteFile(
                vaultRoot: root,
                bookFolder: folder,
                notesFolder: session.vaultNotesFolder,
                chapter: chapter,
                bookTitle: bookTitle
            )
            let absolute = Paths.join(root, computed)
            if fs.exists(absolute) {
                targetRelativeFile = computed
            } else if session.vaultEnabled {
                try? fs.createDirectory(Paths.parent(absolute))
                let heading: String
                if let chapter {
                    let cleanSection = sectionText.trimmingCharacters(in: .whitespacesAndNewlines)
                    heading = cleanSection.isEmpty ? "# Chapter \(chapter)\n\n" : "# Chapter \(chapter) — \(cleanSection)\n\n"
                } else {
                    heading = "# \(bookTitle)\n\n"
                }
                try? fs.writeString(absolute, heading)
                targetRelativeFile = computed
            } else {
                let fallbackBookFile = ObsidianLink.noteFile(
                    vaultRoot: root,
                    bookFolder: folder,
                    notesFolder: session.vaultNotesFolder,
                    chapter: nil,
                    bookTitle: bookTitle
                )
                if fs.exists(Paths.join(root, fallbackBookFile)) {
                    targetRelativeFile = fallbackBookFile
                } else if let existing = (try? fs.list(notesDir))?.sorted().first(where: { $0.hasSuffix(".md") }) {
                    targetRelativeFile = ObsidianLink.displayPath(vaultRoot: root, absolute: Paths.join(notesDir, existing))
                } else if fs.exists(Paths.join(folder, "README.md")) {
                    targetRelativeFile = ObsidianLink.displayPath(vaultRoot: root, absolute: Paths.join(folder, "README.md"))
                } else {
                    targetRelativeFile = computed
                }
            }
        }

        if let file = targetRelativeFile,
           let url = URL(string: ObsidianLink.open(vault: vault, file: file, blockID: blockID)) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func revealVocabulary(_ sender: Any?) {
        revealVocabularyInObsidian()
    }

    @objc func showVaultSettings(_ sender: Any?) {
        guard let session, session.usesVault, let window, vaultSettingsSheet == nil else { return }
        let host = NSHostingController(rootView: VaultBookSettingsForm(session: session) { [weak self] in
            guard let self, let sheet = self.vaultSettingsSheet else { return }
            self.window?.endSheet(sheet)
        })
        host.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: host)
        vaultSettingsSheet = sheet
        window.beginSheet(sheet) { [weak self] _ in
            self?.vaultSettingsSheet = nil
        }
    }

    func revealVocabularyInObsidian() {
        guard let session, session.usesVault, let vault = session.vaultName, let root = session.vaultRoot, let folder = session.bookFolder else { return }
        if session.vaultEnabled {
            session.onVaultSave?()
        }
        let fs = AppEnvironment.current.fs
        let settings = VaultBookSettings(
            notesFolder: session.vaultNotesFolder,
            vocabularyFile: session.vaultVocabularyFile.isEmpty ? nil : session.vaultVocabularyFile
        )
        let absolute = VaultPaths.vocabularyFile(bookFolder: folder, settings: settings, fs: fs)
        if !fs.exists(absolute), session.vaultEnabled {
            try? fs.createDirectory(Paths.parent(absolute))
            let title = session.bookURL.deletingPathExtension().lastPathComponent
            try? fs.writeString(absolute, VocabularyFile.header(title: title) + "\n\n")
        }
        let relative = ObsidianLink.displayPath(vaultRoot: root, absolute: absolute)
        if let url = URL(string: ObsidianLink.open(vault: vault, file: relative, blockID: nil)) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func openVaultFolder(_ sender: Any?) {
        guard let folder = session?.bookFolder else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
    }

    @objc func pauseVault(_ sender: Any?) {
        guard let session else { return }
        session.vaultEnabled.toggle()
        session.onSaveVaultState?()
    }

    @objc func linkVaultFolder(_ sender: Any?) {
        guard let session else { return }
        if session.usesVault {
            var paths = UserDefaults.standard.stringArray(forKey: "reader.unlinkedVaults") ?? []
            if !paths.contains(session.bookURL.path) { paths.append(session.bookURL.path) }
            UserDefaults.standard.set(paths, forKey: "reader.unlinkedVaults")
            session.package.state.vaultBookFolder = nil
            storeVaultLink(nil)
            session.notice = "Unlinked. Reopen the book to use the sidecar."
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Link"
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            _ = self.applyVaultLink(folderPath: url.path)
        }
    }

    @discardableResult
    func applyVaultLink(folderPath: String) -> Bool {
        guard let session else { return false }
        let fs = AppEnvironment.current.fs
        switch VaultFinder.resolve(bookPath: session.bookURL.path, linkedFolder: folderPath, fs: fs) {
        case .vault(let location):
            session.package.state.vaultBookFolder = location.bookFolder
            storeVaultLink(location.bookFolder)
            mergeSidecarIntoVault(location)
            var paths = UserDefaults.standard.stringArray(forKey: "reader.unlinkedVaults") ?? []
            paths.removeAll { $0 == session.bookURL.path }
            UserDefaults.standard.set(paths, forKey: "reader.unlinkedVaults")
            session.notice = "Linked to \(location.bookFolder). Reopen the book to write there."
            return true
        case .missingLink, .none:
            session.notice = "That folder is not inside an Obsidian vault."
            return false
        }
    }

    private func storeVaultLink(_ folder: String?) {
        guard let session else { return }
        let env = AppEnvironment.current
        let fs = env.fs
        var index = LibraryIndex.load(from: env.paths.indexFile, fs: fs)
        if let row = index.documents.firstIndex(where: { $0.bookPath == session.bookURL.path }) {
            index.documents[row].vaultBookFolder = folder
            try? index.save(to: env.paths.indexFile, fs: fs)
        }
    }

    private func mergeSidecarIntoVault(_ location: VaultLocation) {
        guard let session else { return }
        session.flushNoteBodies()
        let fs = AppEnvironment.current.fs
        let directory = VaultPaths.notesDirectory(bookFolder: location.bookFolder, settings: VaultBookSettings.load(bookFolder: location.bookFolder, fs: fs))
        try? fs.createDirectory(directory)
        let name = ChapterFiles.notesFile(chapter: ChapterFiles.number(in: session.sectionTitle), bookTitle: session.bookURL.deletingPathExtension().lastPathComponent)
        let path = Paths.join(directory, name)
        let existing = (try? fs.readString(path)) ?? ""
        let merged = VaultAnnotationSync.mergeSidecarOnce(existing: existing, bookPath: session.bookURL.path, annotations: session.annotations)
        if merged != existing { try? fs.writeString(path, merged) }
    }

    func offerVaultSave() {
        guard let session, session.usesVault, session.vaultLoose, !session.vaultEnabled else { return }
        let key = "reader.vaultOffer." + session.bookURL.path
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        // Never run a modal event loop from windowDidBecomeKey.
        DispatchQueue.main.async { [weak self] in
            self?.presentVaultSaveOffer()
        }
    }

    private func presentVaultSaveOffer() {
        guard let session, session.usesVault, session.vaultLoose, !session.vaultEnabled else { return }
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "This file is in your Obsidian vault"
        alert.informativeText = "Save notes into \(session.bookFolder ?? "the book folder")?"
        alert.addButton(withTitle: "Save to Vault")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let session = self?.session else { return }
            session.vaultEnabled = true
            session.onSaveVaultState?()
        }
    }
}
