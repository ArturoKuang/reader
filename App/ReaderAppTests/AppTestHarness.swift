import AppKit
import Foundation
import PDFKit
import ReaderCore
import ReaderSync
import ReaderTestSupport
import WebKit
import XCTest
@testable import Reader

enum AppStorageMode: String, CaseIterable {
    case sidecar
    case fallback
    case vault
}

struct StagedBook {
    let book: CorpusBook
    let mode: AppStorageMode
    let caseDir: URL
    let bookDir: URL
    let openURL: URL
    let bookFileURL: URL
    let vaultRoot: URL?
    let hashGuard: BookHashGuard

    func cleanup() {
        // Restore write permissions on read-only fallback dirs before removing.
        if mode == .fallback {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bookDir.path)
        }
        try? FileManager.default.removeItem(at: caseDir)
    }
}

enum AppTestHarness {
    static func repoRoot() throws -> URL {
        if let raw = ProcessInfo.processInfo.environment["READER_REPO_ROOT"], !raw.isEmpty {
            return URL(fileURLWithPath: raw).standardizedFileURL
        }
        if let found = CorpusManifest.findRepoRoot() {
            return found
        }
        throw XCTSkip("Could not locate repository root (set READER_REPO_ROOT)")
    }

    static func loadManifest() throws -> (manifest: CorpusManifest, paths: CorpusPaths) {
        let root = try repoRoot()
        let paths = CorpusPaths(repoRoot: root)
        let manifest = try paths.loadManifest()
        return (manifest, paths)
    }

    static func scratchRoot() throws -> URL {
        let raw = try XCTUnwrap(
            ProcessInfo.processInfo.environment["READER_QA_ROOT"],
            "READER_QA_ROOT must be set in test mode"
        )
        return URL(fileURLWithPath: raw).standardizedFileURL
    }

    static func artifactBaseDir() -> URL {
        if let raw = ProcessInfo.processInfo.environment["READER_APPTEST_ARTIFACT_DIR"], !raw.isEmpty {
            return URL(fileURLWithPath: raw, isDirectory: true)
        }
        let tmp = ProcessInfo.processInfo.environment["TMPDIR"] ?? "/private/tmp"
        return URL(fileURLWithPath: tmp, isDirectory: true)
            .appendingPathComponent("reader-check/apptest", isDirectory: true)
    }

    /// Resets per-case state in Application Support and UserDefaults so cases do not bleed into one another.
    static func resetIsolatedAppState() {
        let env = AppEnvironment.current
        let fm = FileManager.default
        let support = env.paths.support
        for name in ["index.json", "marks.md", "settings.json", "Sidecars", "Marks"] {
            let path = Paths.join(support, name)
            try? fm.removeItem(atPath: path)
        }
        UserDefaults.standard.removeObject(forKey: "reader.unlinkedVaults")
        GlobalMarkHub.shared.publish([], source: UUID(), applicationSupport: support, fs: env.fs)
        env.settings.invalidateCache()
        env.fakeHTTPTransport?.reset()
        env.fakeCommandRunner?.reset()
        env.inMemorySecretBackend?.resetCounts()
    }

    static func stageBook(
        _ book: CorpusBook,
        mode: AppStorageMode,
        paths: CorpusPaths,
        caseName: String
    ) throws -> StagedBook {
        let fm = FileManager.default
        let safeCase = sanitizeFileName(caseName)
        let caseDir = try scratchRoot()
            .appendingPathComponent("cases", isDirectory: true)
            .appendingPathComponent("\(safeCase)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: caseDir, withIntermediateDirectories: true)

        let bookDir: URL
        let vaultRoot: URL?
        switch mode {
        case .sidecar:
            bookDir = caseDir.appendingPathComponent("book", isDirectory: true)
            vaultRoot = nil
            try fm.createDirectory(at: bookDir, withIntermediateDirectories: true)
        case .fallback:
            bookDir = caseDir.appendingPathComponent("readonly", isDirectory: true)
            vaultRoot = nil
            try fm.createDirectory(at: bookDir, withIntermediateDirectories: true)
        case .vault:
            let vault = caseDir.appendingPathComponent("TestVault", isDirectory: true)
            try fm.createDirectory(at: vault.appendingPathComponent(".obsidian", isDirectory: true), withIntermediateDirectories: true)
            bookDir = vault.appendingPathComponent("Books/\(book.id)", isDirectory: true)
            try fm.createDirectory(at: bookDir.appendingPathComponent("notes", isDirectory: true), withIntermediateDirectories: true)
            vaultRoot = vault
        }

        let sourceURL = paths.url(for: book)
        let sourceFolder = sourceURL.deletingLastPathComponent().standardizedFileURL
        let destOpenURL = bookDir.appendingPathComponent(book.fileName)
        try fm.copyItem(at: sourceURL, to: destOpenURL)

        var watchedBookFile = destOpenURL
        for resource in book.resources {
            let resSource = paths.url(for: resource, tier: book.tier).standardizedFileURL
            let relPath: String
            let prefix = sourceFolder.path.hasSuffix("/") ? sourceFolder.path : sourceFolder.path + "/"
            if resSource.path.hasPrefix(prefix) {
                relPath = String(resSource.path.dropFirst(prefix.count))
            } else {
                relPath = resSource.lastPathComponent
            }
            let resDest = bookDir.appendingPathComponent(relPath)
            try fm.createDirectory(at: resDest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: resDest.path) {
                try fm.removeItem(at: resDest)
            }
            try fm.copyItem(at: resSource, to: resDest)
            if book.format == .readerNotes, BookKind.from(path: resDest.path) != nil {
                watchedBookFile = resDest
            }
        }

        let guardBooks = [watchedBookFile]
        let hashGuard = try BookHashGuard.snapshot(books: guardBooks, root: bookDir)

        if mode == .fallback {
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bookDir.path)
        }

        return StagedBook(
            book: book,
            mode: mode,
            caseDir: caseDir,
            bookDir: bookDir,
            openURL: destOpenURL,
            bookFileURL: watchedBookFile,
            vaultRoot: vaultRoot,
            hashGuard: hashGuard
        )
    }

    static func openDocument(
        at url: URL,
        timeout: TimeInterval = 20
    ) throws -> (document: ReaderDocument, windowController: ReaderWindowController) {
        var openedDoc: NSDocument?
        var openError: Error?
        var completed = false

        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, error in
            openedDoc = doc
            openError = error
            completed = true
        }

        let finished = waitUntil(timeout: timeout) { completed }
        guard finished else {
            throw ReaderFailure("Timed out opening document at \(url.path)")
        }
        if let openError {
            throw openError
        }
        guard let readerDoc = openedDoc as? ReaderDocument else {
            throw ReaderFailure("Expected ReaderDocument for \(url.path), got \(String(describing: openedDoc))")
        }
        let wcReady = waitUntil(timeout: 5) {
            readerDoc.windowControllers.first is ReaderWindowController
        }
        guard wcReady, let wc = readerDoc.windowControllers.first as? ReaderWindowController else {
            throw ReaderFailure("ReaderDocument did not attach a ReaderWindowController for \(url.path)")
        }
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
        return (readerDoc, wc)
    }

    /// Attempts to open a document and returns the error if opening failed (for broken books).
    static func attemptOpenDocument(
        at url: URL,
        timeout: TimeInterval = 15
    ) -> (document: NSDocument?, error: Error?, timedOut: Bool) {
        var openedDoc: NSDocument?
        var openError: Error?
        var completed = false

        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, error in
            openedDoc = doc
            openError = error
            completed = true
        }

        let finished = waitUntil(timeout: timeout) { completed }
        return (openedDoc, openError, !finished)
    }

    static func waitForSignal(
        _ name: Notification.Name,
        since seq: UInt64,
        documentPath: String? = nil,
        timeout: TimeInterval = 20
    ) -> ReaderSignalEvent? {
        let canonicalTarget = documentPath.map { canonicalPath($0) }
        func match() -> ReaderSignalEvent? {
            AppEnvironment.current.signals.events(since: seq).first { event in
                guard event.name == name.rawValue else { return false }
                guard let canonicalTarget else { return true }
                guard let eventDoc = event.document else { return false }
                return canonicalPath(eventDoc) == canonicalTarget
            }
        }
        if let already = match() { return already }

        var found: ReaderSignalEvent?
        let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
            if let event = note.userInfo?[ReaderSignals.eventUserInfoKey] as? ReaderSignalEvent,
               event.seq > seq {
                if let canonicalTarget {
                    if let doc = event.document, canonicalPath(doc) == canonicalTarget {
                        found = event
                    }
                } else {
                    found = event
                }
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        _ = waitUntil(timeout: timeout) {
            if found != nil { return true }
            if let hit = match() {
                found = hit
                return true
            }
            return false
        }
        return found ?? match()
    }

    @discardableResult
    static func waitUntil(timeout: TimeInterval, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.004))
        }
        return condition()
    }

    static func drainRunLoop(cycles: Int = 2) {
        for _ in 0..<cycles {
            autoreleasepool {
                _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
            }
        }
    }

    static func closeDocument(_ document: ReaderDocument?, windowController: ReaderWindowController?) {
        guard document != nil || windowController != nil else { return }
        autoreleasepool {
            if let wc = windowController {
                wc.window?.close()
            }
            if let doc = document {
                doc.close()
            }
        }
        drainRunLoop(cycles: 3)
    }

    static func closeAllOpenDocuments() {
        let openDocs = NSDocumentController.shared.documents
        let openWindows = NSApp.windows.filter { $0.windowController is ReaderWindowController }
        guard !openDocs.isEmpty || !openWindows.isEmpty else { return }
        autoreleasepool {
            for doc in openDocs {
                for wc in doc.windowControllers {
                    wc.window?.close()
                }
                doc.close()
            }
            for window in openWindows {
                window.close()
            }
        }
        drainRunLoop(cycles: 3)
    }

    static func evaluateJS(
        _ script: String,
        in webView: WKWebView,
        timeout: TimeInterval = 8
    ) throws -> Any? {
        var resultValue: Any?
        var evalError: Error?
        var completed = false

        webView.evaluateJavaScript(script) { value, error in
            resultValue = value
            evalError = error
            completed = true
        }
        let ok = waitUntil(timeout: timeout) { completed }
        guard ok else {
            throw ReaderFailure("Timed out evaluating JavaScript: \(script.prefix(120))")
        }
        if let evalError {
            throw evalError
        }
        return resultValue
    }

    /// Records full §8 / §7.4 failure evidence into `$READER_APPTEST_ARTIFACT_DIR/<case>/` and fails the test.
    static func failWithEvidence(
        caseName: String,
        bookID: String?,
        storageMode: String?,
        step: String,
        expected: String,
        actual: String,
        scratchDir: URL? = nil,
        sidecarDir: URL? = nil,
        window: NSWindow? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let dir = artifactBaseDir().appendingPathComponent(sanitizeFileName(caseName), isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let summary = """
        case: \(caseName)
        book_id: \(bookID ?? "n/a")
        storage_mode: \(storageMode ?? "n/a")
        os: \(os)
        step: \(step)
        expected: \(expected)
        actual: \(actual)
        """
        try? summary.write(to: dir.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)

        let events = AppEnvironment.current.signals.events(since: 0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let signalLines = events.compactMap { event -> String? in
            guard let data = try? encoder.encode(event) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }.joined(separator: "\n")
        try? (signalLines + "\n").write(to: dir.appendingPathComponent("signals.jsonl"), atomically: true, encoding: .utf8)

        if let sidecarDir, fm.fileExists(atPath: sidecarDir.path) {
            let dest = dir.appendingPathComponent("sidecar", isDirectory: true)
            try? fm.removeItem(at: dest)
            try? fm.copyItem(at: sidecarDir, to: dest)
        }
        if let scratchDir, fm.fileExists(atPath: scratchDir.path) {
            let dest = dir.appendingPathComponent("scratch", isDirectory: true)
            try? fm.removeItem(at: dest)
            try? fm.copyItem(at: scratchDir, to: dest)
        }
        if let window, let contentView = window.contentView {
            saveWindowSnapshot(contentView, to: dir.appendingPathComponent("window.png"))
        }

        let message = "[\(bookID ?? "n/a") / \(storageMode ?? "n/a")] step=\(step) expected=\(expected) actual=\(actual) | evidence: \(dir.path)"
        fputs("APPTEST FAILURE: \(message)\n", stderr)
        XCTFail(message, file: file, line: line)
    }

    static func saveWindowSnapshot(_ view: NSView, to url: URL) {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }

    static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func sanitizeFileName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }
}
