import AppKit
import Combine
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var home: HomeWindowController?
    private var settingsWindow: NSWindow?
    private var wordsWindow: NSWindow?
    private var reviewWindow: ReviewWindowController?
    private var shortcutsWindow: NSWindow?
    private var updateWindow: NSWindow?
    private var updateMenuItem: NSMenuItem?
    private var updaterCancellable: AnyCancellable?

    func applicationWillFinishLaunching(_ notification: Notification) {
        buildMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = AppEnvironment.current
        if env.sync != .disabled {
            SyncController.shared.start()
        }
        if env.updater == .live {
            Task { @MainActor in
                self.bindUpdater()
            }
        }
        if env.showsWelcomeOnEmptyLaunch, NSDocumentController.shared.documents.isEmpty {
            showWelcome(nil)
        }
        if env.allowsCLIDiscovery {
            SettingsStore.autoConfigureCLIsInBackground()
        }
        #if READER_E2E
        E2ESocketServer.shared.startIfConfigured()
        #endif
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        #if READER_E2E
        E2ESocketServer.shared.stop()
        #endif
        // Write every open note before sync stops and a staged update replaces the app.
        for case let document as ReaderDocument in NSDocumentController.shared.documents {
            document.flushForTermination()
        }
        let env = AppEnvironment.current
        MainActor.assumeIsolated {
            if env.sync != .disabled {
                SyncController.shared.stop()
            }
            if env.updater == .live {
                AppUpdater.shared.applyStagedUpdateOnQuitIfNeeded()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "reader" {
            guard let link = Self.readerLink(from: url) else { continue }
            if let document = Self.openDocument(matching: link) {
                document.showWindows()
                document.reveal(link)
                continue
            }
            guard let book = Self.resolveBookURL(for: link) else { continue }
            var resolvedLink = link
            resolvedLink.path = book.path
            ReaderDocument.queue(resolvedLink)
            NSDocumentController.shared.openDocument(withContentsOf: book, display: true) { document, _, _ in
                (document as? ReaderDocument)?.reveal(resolvedLink)
            }
        }
    }

    private static func readerLink(from url: URL) -> ReaderLink? {
        if let link = ReaderLink.parse(url.absoluteString) { return link }
        if let query = url.query, let link = ReaderLink.parse("reader://open?\(query)") { return link }
        return nil
    }

    /// SYNC_SPEC §10 D8: Resolve reader:// links by fingerprint first, then path.
    private static func openDocument(matching link: ReaderLink) -> ReaderDocument? {
        let openDocs = NSDocumentController.shared.documents.compactMap { $0 as? ReaderDocument }
        if let fp = link.fingerprint, !fp.isEmpty {
            if let byFP = openDocs.first(where: { $0.session?.fingerprint == fp }) {
                return byFP
            }
        }
        guard !link.path.isEmpty else { return nil }
        let path = URL(fileURLWithPath: link.path).standardizedFileURL.resolvingSymlinksInPath().path
        return openDocs.first { document in
            let candidates = [document.fileURL?.path, document.session?.bookURL.path].compactMap { $0 }
            return candidates.contains { candidate in
                URL(fileURLWithPath: candidate).standardizedFileURL.resolvingSymlinksInPath().path == path
            }
        }
    }

    private static func resolveBookURL(for link: ReaderLink) -> URL? {
        let fm = FileManager.default
        if let fp = link.fingerprint, !fp.isEmpty {
            let index = LibraryIndexRepository.shared.load()
            if let entry = index.documents.first(where: { $0.fingerprint == fp }), fm.fileExists(atPath: entry.bookPath) {
                return URL(fileURLWithPath: entry.bookPath).standardizedFileURL
            }
        }
        guard !link.path.isEmpty else { return nil }
        return URL(fileURLWithPath: link.path).standardizedFileURL
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @MainActor @objc func showWelcome(_ sender: Any?) { showHome(.library) }
    @MainActor @objc func showAllNotes(_ sender: Any?) { showHome(.notes) }

    @MainActor private func showHome(_ place: HomeModel.Place) {
        let controller = home ?? HomeWindowController()
        home = controller
        controller.model.query = ""
        controller.model.place = place
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Clicking the Dock icon with no book open goes home.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showWelcome(nil) }
        return !hasVisibleWindows
    }

    @objc func openDocument(_ sender: Any?) {
        NSDocumentController.shared.openDocument(nil)
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView())
            let window = NSWindow(contentViewController: host)
            window.title = "Reader Settings"
            window.styleMask = [.titled, .closable]
            window.toolbarStyle = .preference
            window.setContentSize(NSSize(width: 560, height: 620))
            settingsWindow = window
        }
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func checkForUpdates(_ sender: Any?) {
        guard AppEnvironment.current.updater == .live else { return }
        Task { @MainActor in
            let updater = AppUpdater.shared
            showUpdateWindow(activateApp: true)
            switch updater.state {
            case .available, .readyToInstall:
                return
            default:
                if !updater.state.isBusy {
                    updater.checkForUpdates(manual: true)
                }
            }
        }
    }

    @MainActor
    func showUpdateWindow(activateApp: Bool = true) {
        if updateWindow == nil {
            let view = UpdateWindowView(
                updater: AppUpdater.shared,
                onInstall: { [weak self] release in
                    self?.installUpdate(release)
                },
                onClose: { [weak self] in
                    self?.updateWindow?.close()
                }
            )
            let host = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: host)
            window.title = "Software Update"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            updateWindow = window
        }
        updateWindow?.center()
        if activateApp {
            updateWindow?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            updateWindow?.orderFront(nil)
        }
    }

    @MainActor
    func installUpdate(_ release: UpdateRelease) {
        guard AppEnvironment.current.updater == .live else { return }
        AppUpdater.shared.installUpdate(
            release,
            beforeExit: { [weak self] in
                self?.prepareForUpdateExit()
            },
            terminate: {
                NSApp.terminate(nil)
            }
        )
    }

    @MainActor
    private func bindUpdater() {
        let updater = AppUpdater.shared
        updater.onPromptForUpdate = { [weak self] _ in
            self?.showUpdateWindow(activateApp: false)
        }
        updaterCancellable = updater.$state.sink { [weak self] state in
            guard let self else { return }
            switch state {
            case .available(let release):
                self.updateMenuItem?.title = "Install Update (main.\(release.buildNumber))…"
            case .readyToInstall(let release, _):
                self.updateMenuItem?.title = "Restart to Update (main.\(release.buildNumber))…"
            case .downloading(let release, _):
                self.updateMenuItem?.title = "Downloading Update (\(release.shortSHA))…"
            case .installing:
                self.updateMenuItem?.title = "Installing Update…"
            default:
                self.updateMenuItem?.title = "Check for Updates…"
            }
        }
    }

    @MainActor
    private func prepareForUpdateExit() {
        // Match applicationWillTerminate: flush & save every open document before stopping sync.
        for document in NSDocumentController.shared.documents {
            if let readerDoc = document as? ReaderDocument {
                readerDoc.flushForTermination()
                readerDoc.save(nil)
            }
        }
        if AppEnvironment.current.sync != .disabled {
            SyncController.shared.stop()
        }
    }

    @objc func showWords(_ sender: Any?) {
        let books = LibraryIndexRepository.shared.load().documents
        let host = NSHostingController(rootView: WordsBrowser(books: books))
        let window = NSWindow(contentViewController: host)
        window.title = "Words"
        window.setContentSize(NSSize(width: 860, height: 560))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        wordsWindow = window
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    @objc func showReview(_ sender: Any?) {
        if reviewWindow == nil {
            reviewWindow = ReviewWindowController()
        }
        reviewWindow?.present()
    }

    @objc func showShortcuts(_ sender: Any?) {
        if shortcutsWindow == nil {
            let host = NSHostingController(rootView: ShortcutsView())
            let window = NSWindow(contentViewController: host)
            window.title = "Keyboard Shortcuts"
            window.setContentSize(NSSize(width: 520, height: 640))
            window.styleMask = [.titled, .closable, .resizable]
            shortcutsWindow = window
        }
        shortcutsWindow?.center()
        shortcutsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func exportAllWords(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "All words.md"
        panel.prompt = "Export"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let csv = url.pathExtension.lowercased() == "csv"
            let (text, missing) = WordLibrary.export(csv: csv)
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                if !missing.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "Some books were skipped"
                    alert.informativeText = missing.joined(separator: "\n")
                    alert.runModal()
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn't export words"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    private func buildMenu() {
        let main = NSMenu()
        let checkUpdatesItem = item("Check for Updates…", #selector(checkForUpdates(_:)))
        updateMenuItem = checkUpdatesItem
        main.addItem(menu("Reader", items: [
            item("About Reader", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            checkUpdatesItem,
            separator(),
            shortcut(.settings, #selector(showSettings(_:))),
            separator(),
            shortcut(.hideReader, #selector(NSApplication.hide(_:))),
            shortcut(.hideOthers, #selector(NSApplication.hideOtherApplications(_:))),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            separator(),
            shortcut(.quitReader, #selector(NSApplication.terminate(_:))),
        ]))
        main.addItem(menu("File", items: [
            shortcut(.openDocument, #selector(openDocument(_:))),
            item("Open in Other Pane…", #selector(ReaderWindowController.openInOtherPane(_:))),
            item("Link to Vault Book Folder…", #selector(ReaderWindowController.linkVaultFolder(_:))),
            separator(),
            shortcut(.exportAllWords, #selector(exportAllWords(_:))),
            shortcut(.exportNotes, #selector(ReaderWindowController.exportNotes(_:))),
            separator(),
            shortcut(.closePaneOrWindow, title: "Close", #selector(ReaderWindowController.closePaneOrWindow(_:))),
            shortcut(.saveDocument, #selector(NSDocument.save(_:))),
        ]))
        main.addItem(menu("Edit", items: [
            shortcut(.undo, Selector(("undo:"))),
            shortcut(.redo, Selector(("redo:"))),
            separator(),
            shortcut(.cut, #selector(NSText.cut(_:))),
            shortcut(.copy, #selector(NSText.copy(_:))),
            shortcut(.copyCitation, #selector(ReaderWindowController.copyCitation(_:))),
            item("Copy All Notes as Markdown", #selector(ReaderWindowController.copyAllNotes(_:))),
            shortcut(.paste, #selector(NSText.paste(_:))),
            shortcut(.selectAll, #selector(ReaderWindowController.selectAll(_:))),
            shortcut(.delete, #selector(ReaderWindowController.delete(_:))),
            separator(),
            shortcut(.find, #selector(ReaderWindowController.find(_:))),
            shortcut(.findNext, #selector(ReaderWindowController.findNext(_:))),
            shortcut(.findPrevious, #selector(ReaderWindowController.findPrevious(_:))),
        ]))
        var viewItems: [NSMenuItem] = [
            shortcut(.hideSidebar, #selector(ReaderWindowController.hideSidebar(_:))),
            shortcut(.showThumbnails, #selector(ReaderWindowController.showThumbnails(_:))),
            shortcut(.showContents, #selector(ReaderWindowController.showContents(_:))),
            shortcut(.showHighlightsAndNotes, #selector(ReaderWindowController.showHighlightsAndNotes(_:))),
            shortcut(.showBookmarks, #selector(ReaderWindowController.showBookmarks(_:))),
            shortcut(.showContactSheet, #selector(ReaderWindowController.showContactSheet(_:))),
            shortcut(.showMarks, #selector(ReaderWindowController.showMarks(_:))),
            separator(),
            shortcut(.continuousScroll, #selector(ReaderWindowController.toggleContinuous(_:))),
            shortcut(.singlePage, #selector(ReaderWindowController.singlePage(_:))),
            shortcut(.twoPages, #selector(ReaderWindowController.twoPages(_:))),
            separator(),
            shortcut(.actualSize, #selector(ReaderWindowController.actualSize(_:))),
            shortcut(.zoomToFit, #selector(ReaderWindowController.zoomToFit(_:))),
            shortcut(.fitWidth, #selector(ReaderWindowController.fitWidth(_:))),
            shortcut(.zoomIn, #selector(ReaderWindowController.zoomIn(_:))),
        ]
        viewItems.append(contentsOf: AppShortcuts.aliasMenuItems(for: .zoomIn, action: #selector(ReaderWindowController.zoomIn(_:))))
        viewItems.append(contentsOf: [
            shortcut(.zoomOut, #selector(ReaderWindowController.zoomOut(_:))),
            shortcut(.zoomToSelection, #selector(ReaderWindowController.zoomToSelection(_:))),
            separator(),
            shortcut(.splitSideBySide, #selector(ReaderWindowController.splitSideBySide(_:))),
            shortcut(.splitHorizontally, #selector(ReaderWindowController.splitHorizontally(_:))),
            shortcut(.focusNextPane, #selector(ReaderWindowController.focusNextPane(_:))),
            shortcut(.focusPreviousPane, #selector(ReaderWindowController.focusPreviousPane(_:))),
            separator(),
            shortcut(.rotateLeft, #selector(ReaderWindowController.rotateLeft(_:))),
            shortcut(.rotateRight, #selector(ReaderWindowController.rotateRight(_:))),
            separator(),
            shortcut(.toggleInspector, #selector(ReaderWindowController.togglePanel(_:))),
            shortcut(.toggleFullScreen, #selector(NSWindow.toggleFullScreen(_:))),
            shortcut(.slideshow, #selector(ReaderWindowController.slideshow(_:))),
            separator(),
            shortcut(.showNotesTab, title: "Notes", #selector(ReaderWindowController.showNotesTab(_:))),
            shortcut(.showWordsTab, title: "Words", #selector(ReaderWindowController.showWordsTab(_:))),
            shortcut(.showAskTab, title: "Ask AI", #selector(ReaderWindowController.showAskTab(_:))),
        ])
        viewItems.append(contentsOf: AppShortcuts.aliasMenuItems(for: .showAskTab, title: "Ask AI", action: #selector(ReaderWindowController.showAskTab(_:))))
        viewItems.append(shortcut(.showMarginNotes, #selector(ReaderWindowController.showMarginNotes(_:))))
        main.addItem(menu("View", items: viewItems))
        main.addItem(menu("Go", items: [
            shortcut(.goBack, #selector(ReaderWindowController.goBack(_:))),
            shortcut(.goForward, #selector(ReaderWindowController.goForward(_:))),
            separator(),
            shortcut(.goToPage, #selector(ReaderWindowController.goToPage(_:))),
            shortcut(.nextPage, #selector(ReaderWindowController.nextPage(_:))),
            shortcut(.previousPage, #selector(ReaderWindowController.previousPage(_:))),
            shortcut(.nextChapter, #selector(ReaderWindowController.nextChapter(_:))),
            shortcut(.previousChapter, #selector(ReaderWindowController.previousChapter(_:))),
        ]))
        var toolItems: [NSMenuItem] = [
            shortcut(.highlight1, #selector(ReaderWindowController.highlight1(_:))),
            shortcut(.highlight2, #selector(ReaderWindowController.highlight2(_:))),
            shortcut(.highlight3, #selector(ReaderWindowController.highlight3(_:))),
            shortcut(.highlight4, #selector(ReaderWindowController.highlight4(_:))),
            shortcut(.highlight5, #selector(ReaderWindowController.highlight5(_:))),
            shortcut(.highlight6, #selector(ReaderWindowController.highlight6(_:))),
            shortcut(.highlightLast, #selector(ReaderWindowController.highlightLast(_:))),
            separator(),
            shortcut(.addNote, #selector(ReaderWindowController.addNote(_:))),
        ]
        toolItems.append(contentsOf: AppShortcuts.aliasMenuItems(for: .addNote, action: #selector(ReaderWindowController.addNote(_:))))
        toolItems.append(contentsOf: [
            shortcut(.lookUp, #selector(ReaderWindowController.lookUp(_:))),
            shortcut(.askAI, #selector(ReaderWindowController.askAI(_:))),
            shortcut(.showChapterBrief, #selector(ReaderWindowController.showChapterBrief(_:))),
            shortcut(.unpackPassage, #selector(ReaderWindowController.unpackPassage(_:))),
            shortcut(.showRecallCheckpoint, #selector(ReaderWindowController.showRecallCheckpoint(_:))),
            item("Explain Simply", #selector(ReaderWindowController.explainSimply(_:))),
            item("Summarize Section", #selector(ReaderWindowController.summarizeSection(_:))),
            separator(),
            shortcut(.readAloud, #selector(ReaderWindowController.toggleReadAloud(_:))),
            item("Read Aloud from Selection", #selector(ReaderWindowController.readAloudFromSelection(_:))),
            item("Use Audiobook When Available", #selector(ReaderWindowController.togglePreferAudiobook(_:))),
            shortcut(.silentPacer, #selector(ReaderWindowController.toggleSilentPacer(_:))),
            shortcut(.focusSpotlight, #selector(ReaderWindowController.toggleFocusSpotlight(_:))),
            separator(),
            shortcut(.bookmarkPage, #selector(ReaderWindowController.bookmarkPage(_:))),
            item("Reveal in Obsidian", #selector(ReaderWindowController.revealInObsidian(_:))),
            item("Reveal Vocabulary in Obsidian", #selector(ReaderWindowController.revealVocabulary(_:))),
            item("Open Vault Folder", #selector(ReaderWindowController.openVaultFolder(_:))),
            item("Pause Saving to Vault", #selector(ReaderWindowController.pauseVault(_:))),
            item("Vault Settings…", #selector(ReaderWindowController.showVaultSettings(_:))),
            shortcut(.showWordsWindow, title: "Words", #selector(showWords(_:))),
        ])
        main.addItem(menu("Tools", items: toolItems))
        main.addItem(menu("Study", items: [
            item("Daily Review…", #selector(showReview(_:)), "r", [.control, .shift]),
            item("Check My Words", #selector(ReaderWindowController.checkMyWords(_:)), "k", [.command, .shift]),
            item("Wrap Up Chapter", #selector(ReaderWindowController.wrapUpChapter(_:)), "l", [.command, .shift]),
            separator(),
            item("Show Re-entry Cue", #selector(ReaderWindowController.showReentryCue(_:))),
        ]))
        main.addItem(menu("Window", items: [
            shortcut(.minimizeWindow, #selector(NSWindow.performMiniaturize(_:))),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
            separator(),
            shortcut(.showWelcome, #selector(showWelcome(_:))),
            shortcut(.showAllNotes, #selector(showAllNotes(_:))),
        ]))
        main.addItem(menu("Help", items: [
            shortcut(.showShortcuts, #selector(showShortcuts(_:))),
        ]))
        if let view = main.item(withTitle: "View")?.submenu {
            let appearance = NSMenu(title: "Appearance")
            for title in ["Original", "Paper", "Quiet", "Night"] {
                let theme = item(title, #selector(ReaderWindowController.chooseTheme(_:)))
                appearance.addItem(theme)
            }
            appearance.addItem(.separator())
            for title in ["Original", "New York", "San Francisco", "Georgia", "Charter", "Iowan"] {
                appearance.addItem(item(title, #selector(ReaderWindowController.chooseFont(_:))))
            }
            appearance.addItem(.separator())
            appearance.addItem(tagged("Tight", #selector(ReaderWindowController.chooseLineSpacing(_:)), 0))
            appearance.addItem(tagged("Comfortable", #selector(ReaderWindowController.chooseLineSpacing(_:)), 1))
            appearance.addItem(tagged("Loose", #selector(ReaderWindowController.chooseLineSpacing(_:)), 2))
            appearance.addItem(.separator())
            appearance.addItem(tagged("Narrow Margins", #selector(ReaderWindowController.chooseMargin(_:)), 0))
            appearance.addItem(tagged("Normal Margins", #selector(ReaderWindowController.chooseMargin(_:)), 1))
            appearance.addItem(tagged("Wide Margins", #selector(ReaderWindowController.chooseMargin(_:)), 2))
            appearance.addItem(item("Justify", #selector(ReaderWindowController.chooseJustify(_:))))
            let appearanceItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
            appearanceItem.submenu = appearance
            view.addItem(appearanceItem)
        }
        if let file = main.item(withTitle: "File")?.submenu {
            let recent = NSMenu(title: "Open Recent")
            recent.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
            let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
            recentItem.submenu = recent
            file.insertItem(recentItem, at: 1)
        }
        NSApp.mainMenu = main
        NSApp.windowsMenu = main.item(withTitle: "Window")?.submenu
        NSApp.helpMenu = main.item(withTitle: "Help")?.submenu
    }

    private func menu(_ title: String, items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu(title: title)
        items.forEach { menu.addItem($0) }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func tagged(_ title: String, _ action: Selector, _ tag: Int) -> NSMenuItem {
        let entry = item(title, action)
        entry.tag = tag
        return entry
    }

    private func shortcut(_ id: ShortcutID, title: String? = nil, _ action: Selector?) -> NSMenuItem {
        AppShortcuts.menuItem(id, title: title, action: action)
    }

    private func item(_ title: String, _ action: Selector?) -> NSMenuItem {
        NSMenuItem(title: title, action: action, keyEquivalent: "")
    }

    private func item(_ title: String, _ action: Selector?, _ key: String, _ modifiers: NSEvent.ModifierFlags) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.keyEquivalentModifierMask = modifiers
        return entry
    }

    private func separator() -> NSMenuItem { .separator() }
}

enum WordLibrary {
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    static func export(csv: Bool) -> (String, [String]) {
        let env = AppEnvironment.current
        let fs = env.fs
        let index = LibraryIndexRepository.shared.load()
        var books: [ExportBook] = []
        var missing: [String] = []
        for entry in index.documents {
            guard fs.isDirectory(entry.sidecarPath) else {
                missing.append(entry.title)
                continue
            }
            books.append(ExportBook(title: entry.title, words: words(in: entry.sidecarPath, fs: fs)))
        }
        let date = dayFormatter.string(from: env.clock.now())
        let text = csv ? WordExport.csv(books: books) : WordExport.markdown(books: books, date: date)
        return (text, missing)
    }

    static func words(in directory: String, fs: FileSystem = AppEnvironment.current.fs) -> [WordEntry] {
        if let package = try? SidecarPackage.read(from: directory, fs: fs), !package.words.words.isEmpty {
            return package.words.words
        }
        for relative in ["learner/vocabulary.md", "words.md"] {
            guard let text = try? fs.readString(Paths.join(directory, relative)) else { continue }
            let entries = VocabularyFile.parse(text)
            if entries.isEmpty { continue }
            return entries.map { entry in
                WordEntry(
                    id: entry.readerOwned ? entry.id : "hand_\(entry.word.lowercased())",
                    word: entry.word,
                    definition: entry.meaning,
                    explanation: entry.plainLanguage,
                    lookups: [LookupEntry(id: "l_\(entry.id)", page: entry.page, section: entry.chapter.map { "Chapter \($0)" }, quote: entry.word, sentence: entry.bookContext, date: entry.added)]
                )
            }
        }
        return []
    }
}
