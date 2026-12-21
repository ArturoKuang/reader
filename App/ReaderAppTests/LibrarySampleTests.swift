import Foundation
import ReaderCore
import XCTest
@testable import Reader

final class LibrarySampleTests: XCTestCase {
    func testSampleIsLocalAndPreservesAnExistingCopy() throws {
        let root = try AppTestHarness.scratchRoot().resolvingSymlinksInPath()
        let destination = ReaderSample.url
        let directory = destination.deletingLastPathComponent()
        let fm = FileManager.default
        // Canonicalize the existing parent. The Samples directory does not exist
        // yet and Foundation can leave /tmp unresolved for a nonexistent URL.
        let support = directory.deletingLastPathComponent().resolvingSymlinksInPath()
        guard AppEnvironment.current.isTestMode,
              support.path.hasPrefix(root.path + "/"),
              directory.lastPathComponent == "Samples",
              !fm.fileExists(atPath: directory.path) else {
            return XCTFail("Expected fresh samples in isolated support at \(support.path) under \(root.path)")
        }
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
        defer {
            AppTestHarness.closeAllOpenDocuments()
            AppTestHarness.resetIsolatedAppState()
            try? fm.removeItem(at: directory)
        }
        let source = try XCTUnwrap(Bundle.main.url(forResource: "gravity", withExtension: "md"))
        let original = try Data(contentsOf: source)
        XCTAssertEqual(ReaderSample.fingerprint, "sha256:" + SHA256.hex(original))
        XCTAssertTrue(ReaderSample.matches(destination))
        XCTAssertFalse(ReaderSample.matches(root.appendingPathComponent(destination.lastPathComponent)))
        XCTAssertFalse(fm.fileExists(atPath: destination.path))

        // A reader may have edited the local copy outside the app.
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = Data("# My own edition".utf8)
        try fixture.write(to: destination, options: .withoutOverwriting)
        XCTAssertEqual(try ReaderSample.prepare(), destination)
        XCTAssertEqual(try Data(contentsOf: destination), fixture)
        try fm.removeItem(at: destination)

        let book = try ReaderSample.prepare()
        XCTAssertEqual(try Data(contentsOf: book), original)
        let (doc, wc) = try AppTestHarness.openDocument(at: book)
        let session = try XCTUnwrap(doc.session)
        XCTAssertEqual(session.bookKind, .markdown)
        XCTAssertFalse(session.usesVault)
        XCTAssertFalse(session.supportsSync)
        XCTAssertEqual(session.sidebar, .hidden)
        XCTAssertFalse(session.panelVisible)
        wc.showContents(nil)
        wc.showWordsTab(nil)
        XCTAssertEqual(session.sidebar, .tableOfContents)
        XCTAssertTrue(session.panelVisible)
        AppTestHarness.closeDocument(doc, windowController: wc)

        let (reopened, second) = try AppTestHarness.openDocument(at: book)
        let restored = try XCTUnwrap(reopened.session)
        XCTAssertEqual(restored.sidebar, .tableOfContents)
        XCTAssertTrue(restored.panelVisible)
        XCTAssertEqual(restored.panelTab, .words)
        AppTestHarness.closeDocument(reopened, windowController: second)
        XCTAssertEqual(try Data(contentsOf: book), original)
    }
}
