import XCTest
import ReaderCore
@testable import ReaderSync

final class SyncInFlightEditTests: XCTestCase {
    private func makeMockServerAndEngine() throws -> (SyncEngine, MockTransport, URL) {
        let transport = MockTransport()
        let (engine, credentials, dir) = try makeEngine(transport: transport)
        try credentials.save(account: SyncKeychainAccount.credential, secret: "cred")
        engine.http.credential = "cred"
        return (engine, transport, dir)
    }

    /// Regression for Bug 6B: filtering out a pending projection record must NOT drop it
    /// from memory or SQLite; it must remain queued until accepted or superseded.
    func testSkippedPendingProjectionRecordIsNotDropped() async throws {
        let (engine, transport, dir) = try makeMockServerAndEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pulledChanges: [[String: Any]] = [
            [
                "bookId": "book-1",
                "kind": "note",
                "id": "n_keep",
                "version": 2,
                "seq": 10,
                "deviceId": "dev-phone",
                "deleted": false,
                "payload": [
                    "quote": "q1",
                    "prefix": "",
                    "suffix": "",
                    "body": "Remote note 1",
                    "ai": false,
                    "scope": "passage",
                    "extras": [:],
                ],
            ],
            [
                "bookId": "book-1",
                "kind": "note",
                "id": "n_skip",
                "version": 2,
                "seq": 11,
                "deviceId": "dev-phone",
                "deleted": false,
                "payload": [
                    "quote": "q2",
                    "prefix": "",
                    "suffix": "",
                    "body": "Remote note 2",
                    "ai": false,
                    "scope": "passage",
                    "extras": [:],
                ],
            ],
        ]

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 11, "hasMore": false, "changes": pulledChanges])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine.sync()

        let accepted = engine.takePendingProjectionRecords(forBookIds: ["book-1"]) { $0.recordId != "n_skip" }
        XCTAssertEqual(accepted.map(\.recordId), ["n_keep"])

        // Skipped record must still be persisted in SQLite (surviving restart) and returned later.
        let reloadedStore = try SyncStore(directory: dir)
        XCTAssertEqual(reloadedStore.pendingProjectionEnvelopes(forBookIds: ["book-1"]).map(\.recordId), ["n_skip"])

        let remaining = engine.takePendingProjectionRecords(forBookIds: ["book-1"])
        XCTAssertEqual(remaining.map(\.recordId), ["n_skip"], "Skipped remote record must remain queued for projection")
    }

    /// Regression for Bug 6A: an edit typed in memory while `engine.sync(...)` is awaiting the
    /// network must not be overwritten by a pulled remote update for the same note, and must
    /// stage against its pre-sync baseVersion so the follow-up push opens a real conflict.
    func testMidPassNoteEditIsNotOverwrittenAndOpensConflictAgainstPreSyncBaseVersion() async throws {
        let (engine, transport, dir) = try makeMockServerAndEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-1"
        let sha = SHA256.hex(Data("pdf-bytes".utf8))
        engine.store.rememberBook(
            sha256: sha,
            bookId: bookId,
            format: "pdf",
            title: "Book",
            filename: "book.pdf",
            docId: nil,
            size: 9,
            waitingForSpace: false
        )

        let originalNote = NoteEntry(id: "n_1", page: 1, quote: "passage", prefix: "", suffix: "", body: "Original v1")
        let untouchedNote = NoteEntry(id: "n_2", page: 2, quote: "other", prefix: "", suffix: "", body: "Untouched v1")
        engine.store.upsertRecord(LocalRecordState(
            bookId: bookId,
            kind: .note,
            recordId: "n_1",
            serverVersion: 1,
            dirty: false,
            deleted: false,
            payloadJSON: JSONSupport.data(RecordAdapter.notePayload(originalNote, highlightId: nil))
        ))
        engine.store.upsertRecord(LocalRecordState(
            bookId: bookId,
            kind: .note,
            recordId: "n_2",
            serverVersion: 1,
            dirty: false,
            deleted: false,
            payloadJSON: JSONSupport.data(RecordAdapter.notePayload(untouchedNote, highlightId: nil))
        ))

        // Capture pre-sync baseline BEFORE awaiting `engine.sync(...)`.
        let baseline = SessionSyncBaseline(
            highlights: [],
            notes: [originalNote, untouchedNote],
            words: [],
            store: engine.store,
            bookIds: [bookId]
        )

        var pushedBaseVersions: [(recordId: String, baseVersion: Int, body: String?)] = []
        var pullCount = 0

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                pullCount += 1
                if pullCount == 1 {
                    return jsonResponse(200, [
                        "serverId": "srv_1",
                        "cursor": 20,
                        "hasMore": false,
                        "changes": [
                            [
                                "bookId": bookId,
                                "kind": "note",
                                "id": "n_1",
                                "version": 2,
                                "seq": 19,
                                "deviceId": "dev-phone",
                                "deleted": false,
                                "payload": [
                                    "quote": "passage",
                                    "prefix": "",
                                    "suffix": "",
                                    "body": "Phone edit v2",
                                    "ai": false,
                                    "scope": "passage",
                                    "extras": [:],
                                ],
                            ],
                            [
                                "bookId": bookId,
                                "kind": "note",
                                "id": "n_2",
                                "version": 2,
                                "seq": 20,
                                "deviceId": "dev-phone",
                                "deleted": false,
                                "payload": [
                                    "quote": "other",
                                    "prefix": "",
                                    "suffix": "",
                                    "body": "Phone edit to n_2",
                                    "ai": false,
                                    "scope": "passage",
                                    "extras": [:],
                                ],
                            ],
                        ],
                    ])
                }
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 20, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                var results: [[String: Any]] = []
                for c in changes {
                    let cid = c["changeId"] as? String ?? ""
                    let rid = c["id"] as? String ?? ""
                    let base = c["baseVersion"] as? Int ?? -1
                    let noteBody = (c["payload"] as? [String: Any])?["body"] as? String
                    pushedBaseVersions.append((rid, base, noteBody))
                    // Server head is at v2, so baseVersion == 1 properly triggers a conflict!
                    if rid == "n_1" && base < 2 {
                        results.append(["changeId": cid, "status": "conflict", "conflictId": "cf_midpass"])
                    } else {
                        results.append(["changeId": cid, "status": "applied", "version": base + 1])
                    }
                }
                return jsonResponse(200, ["results": results])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        // Pass 1: sync pulls Phone's edits to n_1 (v2) and n_2 (v2).
        try await engine.sync()

        // Meanwhile, during the pass, the user edited n_1 in memory!
        let midPassLocalNote = NoteEntry(id: "n_1", page: 1, quote: "passage", prefix: "", suffix: "", body: "Mac mid-pass edit")
        let plan = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: baseline,
            liveHighlights: [],
            liveNotes: [midPassLocalNote, untouchedNote],
            liveWords: []
        )

        // n_2 (untouched) projects safely; n_1 (edited mid-pass) MUST NOT project over the user's edit!
        XCTAssertEqual(plan.recordsToProject.map(\.recordId), ["n_2"])
        XCTAssertEqual(plan.stagedConflictRecordIds, ["n_1"])
        XCTAssertTrue(plan.needsFollowUpSync)

        // Verify n_1 was staged in the outbox with pre-sync baseVersion == 1 (NOT pulled v2!).
        let outboxItem = try XCTUnwrap(engine.store.outbox().first { $0.recordId == "n_1" })
        XCTAssertEqual(outboxItem.baseVersion, 1, "Mid-pass edit must push against pre-sync baseVersion 1 so server detects conflict against v2")
        XCTAssertEqual(engine.store.record(bookId: bookId, kind: .note, recordId: "n_1")?.dirty, true)

        // Pass 2: follow-up sync pushes n_1 with baseVersion 1 -> server sees conflict!
        try await engine.sync()
        let pushed = try XCTUnwrap(pushedBaseVersions.first { $0.recordId == "n_1" })
        XCTAssertEqual(pushed.baseVersion, 1)
        XCTAssertEqual(pushed.body, "Mac mid-pass edit")
    }

    /// An active uncommitted note editor (user typing in NoteEditBuffer before flush) must keep
    /// the pulled remote note queued instead of projecting over it or dropping it.
    func testActiveNoteEditorKeepsRemoteNoteQueuedUntilEditorCloses() async throws {
        let (engine, transport, dir) = try makeMockServerAndEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-1"
        let original = NoteEntry(id: "n_edit", page: 1, quote: "q", prefix: "", suffix: "", body: "v1")
        let baseline = SessionSyncBaseline(highlights: [], notes: [original], words: [], store: engine.store, bookIds: [bookId])

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, [
                    "serverId": "srv_1",
                    "cursor": 5,
                    "hasMore": false,
                    "changes": [[
                        "bookId": bookId,
                        "kind": "note",
                        "id": "n_edit",
                        "version": 2,
                        "seq": 5,
                        "deviceId": "dev-phone",
                        "deleted": false,
                        "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "Phone v2", "ai": false, "scope": "passage", "extras": [:]],
                    ]],
                ])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine.sync()

        // While active editor is open on n_edit, do not project, do not drop, and do NOT request
        // an immediate follow-up sync (which would spin in SyncController's syncAgain loop).
        let whileEditing = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: baseline,
            liveHighlights: [],
            liveNotes: [original],
            liveWords: [],
            activeEditingNoteIDs: ["n_edit"]
        )
        XCTAssertTrue(whileEditing.recordsToProject.isEmpty)
        XCTAssertEqual(whileEditing.skippedPendingRecords.map(\.recordId), ["n_edit"])
        XCTAssertEqual(whileEditing.deferredForActiveEditors.map(\.recordId), ["n_edit"])
        XCTAssertFalse(whileEditing.needsFollowUpSync, "Open unchanged editor must not trigger an immediate follow-up sync loop")

        // Repeating projection while the editor remains open must also keep it queued with no retry loop.
        let whileStillEditing = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: baseline,
            liveHighlights: [],
            liveNotes: [original],
            liveWords: [],
            activeEditingNoteIDs: ["n_edit"]
        )
        XCTAssertTrue(whileStillEditing.recordsToProject.isEmpty)
        XCTAssertEqual(whileStillEditing.skippedPendingRecords.map(\.recordId), ["n_edit"])
        XCTAssertEqual(whileStillEditing.deferredForActiveEditors.map(\.recordId), ["n_edit"])
        XCTAssertFalse(whileStillEditing.needsFollowUpSync)

        // Once the user closes the editor without modifying the note, retrying projection applies it!
        let afterClosing = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: baseline,
            liveHighlights: [],
            liveNotes: [original],
            liveWords: [],
            activeEditingNoteIDs: []
        )
        XCTAssertEqual(afterClosing.recordsToProject.map(\.recordId), ["n_edit"])
        XCTAssertTrue(afterClosing.skippedPendingRecords.isEmpty)
        XCTAssertTrue(afterClosing.deferredForActiveEditors.isEmpty)
        XCTAssertFalse(afterClosing.needsFollowUpSync)
        XCTAssertTrue(engine.peekPendingProjectionRecords(forBookIds: [bookId]).isEmpty)
    }

    /// If the user edits the note while the editor was open and then closes the editor,
    /// retrying projection against the saved pre-sync baseline stages a conflict instead of overwriting.
    func testActiveNoteEditorClosedWithLocalEditStagesConflictAgainstSavedBaseline() async throws {
        let (engine, transport, dir) = try makeMockServerAndEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-1"
        let original = NoteEntry(id: "n_edit", page: 1, quote: "q", prefix: "", suffix: "", body: "v1")
        engine.store.upsertRecord(LocalRecordState(
            bookId: bookId,
            kind: .note,
            recordId: "n_edit",
            serverVersion: 1,
            dirty: false,
            deleted: false,
            payloadJSON: JSONSupport.data(RecordAdapter.notePayload(original, highlightId: nil))
        ))
        let baseline = SessionSyncBaseline(highlights: [], notes: [original], words: [], store: engine.store, bookIds: [bookId])

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, [
                    "serverId": "srv_1",
                    "cursor": 5,
                    "hasMore": false,
                    "changes": [[
                        "bookId": bookId,
                        "kind": "note",
                        "id": "n_edit",
                        "version": 2,
                        "seq": 5,
                        "deviceId": "dev-phone",
                        "deleted": false,
                        "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "Phone v2", "ai": false, "scope": "passage", "extras": [:]],
                    ]],
                ])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine.sync()

        // Step 1: editor is open — deferred without triggering a sync loop.
        let deferred = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: baseline,
            liveHighlights: [],
            liveNotes: [original],
            liveWords: [],
            activeEditingNoteIDs: ["n_edit"]
        )
        XCTAssertTrue(deferred.recordsToProject.isEmpty)
        XCTAssertEqual(deferred.deferredForActiveEditors.map(\.recordId), ["n_edit"])
        XCTAssertFalse(deferred.needsFollowUpSync)

        // Step 2: user finishes typing and closes the editor.
        let edited = NoteEntry(id: "n_edit", page: 1, quote: "q", prefix: "", suffix: "", body: "Mac editor save")
        let afterCloseWithEdit = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: baseline,
            liveHighlights: [],
            liveNotes: [edited],
            liveWords: [],
            activeEditingNoteIDs: []
        )
        XCTAssertTrue(afterCloseWithEdit.recordsToProject.isEmpty)
        XCTAssertEqual(afterCloseWithEdit.stagedConflictRecordIds, ["n_edit"])
        XCTAssertTrue(afterCloseWithEdit.needsFollowUpSync)
        let outbox = try XCTUnwrap(engine.store.outbox().first { $0.recordId == "n_edit" })
        XCTAssertEqual(outbox.baseVersion, 1, "Deferred editor edit must still stage against pre-sync baseVersion 1")
    }

    /// Mid-pass local delete, highlight color change, and word edit must all be protected.
    func testMidPassDeleteHighlightAndWordEditsAreProtected() async throws {
        let (engine, transport, dir) = try makeMockServerAndEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-1"
        let origNote = NoteEntry(id: "n_del", page: 1, quote: "q", prefix: "", suffix: "", body: "v1")
        let origHL = HighlightEntry(id: "h_1", color: 1, page: 1, quote: "q", prefix: "", suffix: "")
        let origWord = WordEntry(id: "w_lucid", word: "lucid", definition: "clear v1")

        engine.store.upsertRecord(LocalRecordState(bookId: bookId, kind: .note, recordId: "n_del", serverVersion: 3, dirty: false, deleted: false, payloadJSON: JSONSupport.data(RecordAdapter.notePayload(origNote, highlightId: nil))))
        engine.store.upsertRecord(LocalRecordState(bookId: bookId, kind: .highlight, recordId: "h_1", serverVersion: 4, dirty: false, deleted: false, payloadJSON: JSONSupport.data(RecordAdapter.highlightPayload(origHL))))
        engine.store.upsertRecord(LocalRecordState(bookId: bookId, kind: .word, recordId: "w_lucid", serverVersion: 2, dirty: false, deleted: false, payloadJSON: JSONSupport.data(RecordAdapter.wordPayload(origWord))))

        let baseline = SessionSyncBaseline(
            highlights: [origHL],
            notes: [origNote],
            words: [origWord],
            store: engine.store,
            bookIds: [bookId]
        )

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, [
                    "serverId": "srv_1",
                    "cursor": 30,
                    "hasMore": false,
                    "changes": [
                        [
                            "bookId": bookId, "kind": "note", "id": "n_del", "version": 4, "seq": 28, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "Phone edited", "ai": false, "scope": "passage", "extras": [:]],
                        ],
                        [
                            "bookId": bookId, "kind": "highlight", "id": "h_1", "version": 5, "seq": 29, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["color": 5, "quote": "q", "prefix": "", "suffix": "", "rects": [], "extras": [:]],
                        ],
                        [
                            "bookId": bookId, "kind": "word", "id": "w_lucid", "version": 3, "seq": 30, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["word": "lucid", "definition": "Phone def", "learned": false, "extras": [:]],
                        ],
                    ],
                ])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine.sync()

        // Mid-pass: deleted n_del, changed h_1 color to 3, edited w_lucid definition.
        let editedHL = HighlightEntry(id: "h_1", color: 3, page: 1, quote: "q", prefix: "", suffix: "")
        let editedWord = WordEntry(id: "w_lucid", word: "lucid", definition: "Mac def")
        let plan = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: baseline,
            liveHighlights: [editedHL],
            liveNotes: [],
            liveWords: [editedWord]
        )

        XCTAssertTrue(plan.recordsToProject.isEmpty, "None of the locally mutated records should be overwritten")
        XCTAssertEqual(Set(plan.stagedConflictRecordIds), ["n_del", "h_1", "w_lucid"])
        XCTAssertTrue(plan.needsFollowUpSync)

        let outboxById = Dictionary(uniqueKeysWithValues: engine.store.outbox().map { ($0.recordId, $0) })
        XCTAssertEqual(outboxById["n_del"]?.deleted, true)
        XCTAssertEqual(outboxById["n_del"]?.baseVersion, 3)
        XCTAssertEqual(outboxById["h_1"]?.baseVersion, 4)
        XCTAssertEqual(outboxById["w_lucid"]?.baseVersion, 2)
    }
}
