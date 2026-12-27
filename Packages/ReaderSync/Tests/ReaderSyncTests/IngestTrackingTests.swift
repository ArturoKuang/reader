import XCTest
import ReaderCore
@testable import ReaderSync

final class IngestTrackingTests: XCTestCase {
    private func snapshot(page: Int = 1, sha256: String = "abc") -> BookSyncSnapshot {
        BookSyncSnapshot(
            fileURL: URL(fileURLWithPath: "/tmp/book.pdf"), sha256: sha256, fileSize: 10, format: "pdf",
            title: "book", docId: nil, highlights: [], notes: [], words: [], locator: .pdf(page: page)
        )
    }

    func testSignatureFollowsTheFileAndTheContent() {
        let stamp = BookFileStamp(size: 10, modified: Date(timeIntervalSince1970: 1), inode: 1)
        let base = BookIngestSignature(file: stamp, snapshot: snapshot())
        XCTAssertEqual(base, BookIngestSignature(file: stamp, snapshot: snapshot(sha256: "sha256:abc")))
        XCTAssertNotEqual(base, BookIngestSignature(file: stamp, snapshot: snapshot(page: 2)))
        XCTAssertNotEqual(base, BookIngestSignature(file: stamp, snapshot: snapshot(sha256: "def")))
        var touched = stamp
        touched.modified = Date(timeIntervalSince1970: 2)
        XCTAssertNotEqual(base, BookIngestSignature(file: touched, snapshot: snapshot()))
    }

    func testSignatureFollowsTheLineButNotTheTimeItWasRead() {
        let stamp = BookFileStamp(size: 10, modified: Date(timeIntervalSince1970: 1), inode: 1)
        func signature(_ line: String?, read: String) -> BookIngestSignature {
            var snapshot = snapshot()
            snapshot.place = PlaceRead(read: read, line: line, section: "Chapter 3")
            return BookIngestSignature(file: stamp, snapshot: snapshot)
        }
        XCTAssertEqual(signature("One.", read: "2026-01-01T00:00:00Z"), signature("One.", read: "2026-01-02T00:00:00Z"))
        XCTAssertNotEqual(signature("One.", read: "2026-01-01T00:00:00Z"), signature("Two.", read: "2026-01-01T00:00:00Z"))
    }

    func testAPlaceKeepsTheTimeItWasReachedUntilItMoves() async throws {
        let (engine, _, directory) = try makeEngine(transport: MockTransport())
        defer { try? FileManager.default.removeItem(at: directory) }
        engine.store.rememberBook(sha256: "abc", bookId: "b1", format: "pdf", title: "t", filename: "t.pdf", docId: nil, size: 1, waitingForSpace: false)
        func ingest(page: Int = 1, _ line: String?, read: String) async throws -> [String?] {
            var snapshot = snapshot(page: page)
            snapshot.place = line.map { PlaceRead(read: read, line: $0, section: nil) }
            snapshot.notes = [NoteEntry(id: "n_\(read)", quote: "", body: read)]
            try? await engine.ingest(snapshot)
            let extras = try engine.store.outbox().last { $0.kind == .position }?.payloadJSON.map { try JSONSupport.jsonObject(from: $0) }?.object("extras")
            return [extras?.string("line"), extras?.string("read")]
        }
        let first = try await ingest("One.", read: "2026-01-01T00:00:00Z")
        XCTAssertEqual(first, ["One.", "2026-01-01T00:00:00Z"])
        let noteArrived = try await ingest("One.", read: "2026-01-02T00:00:00Z")
        XCTAssertEqual(noteArrived, first)
        let hidden = try await ingest(nil, read: "2026-01-03T00:00:00Z")
        XCTAssertEqual(hidden, first, "The page is not on screen yet")
        let moved = try await ingest("Two.", read: "2026-01-04T00:00:00Z")
        XCTAssertEqual(moved, ["Two.", "2026-01-04T00:00:00Z"])
        let turned = try await ingest(page: 2, "Two.", read: "2026-01-05T00:00:00Z")
        XCTAssertEqual(turned, ["Two.", "2026-01-05T00:00:00Z"])
    }

    func testStampChangesWhenTheFileIsRewritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reader-stamp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(BookFileStamp(url: url))
        try Data("one".utf8).write(to: url)
        let first = try XCTUnwrap(BookFileStamp(url: url))
        XCTAssertEqual(BookFileStamp(url: url), first)
        try Data("longer".utf8).write(to: url)
        XCTAssertNotEqual(BookFileStamp(url: url), first)
    }

    func testReingestIsNeededOnlyWhileSomethingIsOwed() throws {
        let (engine, _, directory) = try makeEngine(transport: MockTransport())
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertTrue(engine.needsReingest(sha256: "abc"), "an unregistered book")

        func remember(waiting: Bool) {
            engine.store.rememberBook(sha256: "abc", bookId: "b1", format: "pdf", title: "t", filename: "t.pdf", docId: nil, size: 1, waitingForSpace: waiting)
        }
        remember(waiting: false)
        XCTAssertFalse(engine.needsReingest(sha256: "abc"))

        remember(waiting: true)
        XCTAssertTrue(engine.needsReingest(sha256: "abc"), "an upload waiting for space")
        remember(waiting: false)
        engine.store.clearWaiting(sha256: "abc")

        engine.store.upsertRecord(LocalRecordState(bookId: "b1", kind: .note, recordId: "n1", serverVersion: 0, dirty: true, deleted: false, payloadJSON: nil))
        XCTAssertTrue(engine.needsReingest(sha256: "abc"), "a dirty record with nothing queued to send it")

        let item = OutboxItem(changeId: "c1", batchId: "bt1", bookId: "b1", kind: .note, recordId: "n1", baseVersion: 0, deleted: false, payloadJSON: nil, clientTime: "2026-01-01T00:00:00Z")
        engine.store.mergeOutbox(for: ("b1", .note, "n1"), into: item)
        XCTAssertFalse(engine.needsReingest(sha256: "abc"), "the outbox will send it")
    }
}
