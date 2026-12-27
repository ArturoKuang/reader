import AppKit
import ReaderCore
import ReaderTestSupport
import XCTest
@testable import Reader

/// The library window, the way back to it, and the reader window's few buttons.
@MainActor
final class HomeWindowTests: XCTestCase {
    private var staged: [StagedBook] = []

    override func setUp() {
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
    }

    override func tearDown() {
        AppTestHarness.closeAllOpenDocuments()
        staged.forEach { $0.cleanup() }
        staged = []
        AppTestHarness.resetIsolatedAppState()
    }

    private func open(_ id: String, named name: String) throws -> (doc: ReaderDocument, session: ReaderSession, window: ReaderWindowController) {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try AppTestHarness.stageBook(try XCTUnwrap(manifest.book(id: id)), mode: .sidecar, paths: paths, caseName: name)
        staged.append(book)
        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: book.openURL)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: book.bookFileURL.path))
        return (doc, try XCTUnwrap(doc.session), wc)
    }

    private func loadedHome() -> HomeModel {
        let model = HomeModel()
        var done = false
        Task {
            await model.refresh()
            done = true
        }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { done })
        return model
    }

    func testTheLastBookReadComesFirstWithItsLineAndSearchReachesInsideBooks() throws {
        let pdf = try open("pdf-text-10p", named: "home-pdf")
        AppTestHarness.closeDocument(pdf.doc, windowController: pdf.window)
        let journal = try open("markdown-journal", named: "home-md")
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { journal.window.webController?.lineInView()?.last.map { ".!?".contains($0) } == true }, "The page gives a sentence, not the heading above it")
        AppTestHarness.closeDocument(journal.doc, windowController: journal.window)

        let model = loadedHome()
        XCTAssertEqual(model.books.map(\.fingerprint), [journal.session.fingerprint, pdf.session.fingerprint])
        XCTAssertEqual(model.books.first?.line?.last, ".")
        XCTAssertNotNil(model.books.first?.read)

        model.query = "lazy dog"
        XCTAssertTrue(model.isSearching)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !model.found.reading })
        let line = try XCTUnwrap(model.found.lines.first)
        XCTAssertEqual(line.match, "lazy dog")
        XCTAssertEqual(line.position.page, 3)
        model.query = ""
        XCTAssertTrue(model.found.isEmpty)
        try staged.forEach { try $0.hashGuard.verify() }
    }

    func testRemovingABookFromTheLibraryLeavesItsFilesAndOpeningItBringsItBack() throws {
        let first = try open("markdown-journal", named: "home-hide")
        let url = first.session.bookURL
        AppTestHarness.closeDocument(first.doc, windowController: first.window)
        let model = loadedHome()
        model.hide(try XCTUnwrap(model.books.first))
        let hidden = loadedHome()
        XCTAssertTrue(hidden.books.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        let (doc, wc) = try AppTestHarness.openDocument(at: url)
        AppTestHarness.closeDocument(doc, windowController: wc)
        let back = loadedHome()
        XCTAssertEqual(back.books.map(\.bookPath).map(AppTestHarness.canonicalPath), [AppTestHarness.canonicalPath(url.path)])
    }

    func testBackAppearsOnlyOnceThereIsSomewhereToGo() throws {
        let book = try open("pdf-outline", named: "home-toolbar")
        let toolbar = try XCTUnwrap(book.window.window?.toolbar)
        func item(_ id: NSToolbarItem.Identifier) -> NSToolbarItem? { toolbar.items.first { $0.itemIdentifier == id } }
        let history = try XCTUnwrap(item(.backForward))
        XCTAssertTrue(history.isHidden)
        XCTAssertEqual(item(.syncStatus)?.isHidden, true, "Sync has nothing to say while it is well")
        XCTAssertEqual(item(.vault)?.isHidden, true)
        XCTAssertNotNil(item(.library)?.action)

        book.session.recordJump(from: ReadingPosition(page: 1), to: ReadingPosition(page: 2))
        XCTAssertFalse(history.isHidden)
        let control = try XCTUnwrap(history.view as? NSSegmentedControl)
        XCTAssertTrue(control.isEnabled(forSegment: 0))
        XCTAssertFalse(control.isEnabled(forSegment: 1))
        book.window.goBack(nil)
        XCTAssertFalse(control.isEnabled(forSegment: 0))
        XCTAssertTrue(control.isEnabled(forSegment: 1))
    }

    func testASpokenSentenceIsSelectedWhereItStands() throws {
        for id in ["pdf-text-10p", "markdown-journal"] {
            let book = try open(id, named: "home-spoken-\(id)")
            let pane = try XCTUnwrap(book.window.activePaneController)
            var plans: [TTSChapterPlan] = []
            pane.buildTTSChapters { plans = $0 }
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !plans.isEmpty })
            let plan = try XCTUnwrap(plans.first { $0.segments.count > 1 })
            let spoken = plan.segments[1]
            var found: Bool?
            pane.selectText(at: try XCTUnwrap(plan.sentence(at: 1))) { found = $0 }
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { found != nil })
            XCTAssertEqual(found, true, id)
            let selected = (book.session.selection?.text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            XCTAssertTrue(selected.contains(spoken.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")), "\(id): \(selected)")
            AppTestHarness.closeDocument(book.doc, windowController: book.window)
        }
    }
}
