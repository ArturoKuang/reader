import XCTest
import SQLite3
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

    /// QA P1 reproduction: with a note editor open on v1, remote advances to v2 (and even v3),
    /// projection is deferred, and another sync runs while the editor stays open.
    /// - While the Mac draft is still unchanged, ingesting the snapshot must NOT overwrite remote v2/v3.
    /// - Once the Mac draft flushes while the editor stays open, ingesting it MUST queue against
    ///   pinned baseVersion 1 (never v2 or v3) so the server opens a real conflict.
    func testSecondSyncWhileNoteEditorOpenPinsBaseVersionAndOpensConflict() async throws {
        let (engine, transport, dir) = try makeMockServerAndEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookURL = dir.appendingPathComponent("book.pdf")
        let bookBytes = Data("pdf-bytes-pinned".utf8)
        try bookBytes.write(to: bookURL)
        let sha = SHA256.hex(bookBytes)
        let bookId = "book-pinned"
        engine.store.rememberBook(
            sha256: sha,
            bookId: bookId,
            format: "pdf",
            title: "Book",
            filename: "book.pdf",
            docId: nil,
            size: bookBytes.count,
            waitingForSpace: false
        )

        let v1Note = NoteEntry(id: "n_1", page: 1, quote: "q", prefix: "", suffix: "", body: "Original v1")
        engine.store.upsertRecord(LocalRecordState(
            bookId: bookId,
            kind: .note,
            recordId: "n_1",
            serverVersion: 1,
            dirty: false,
            deleted: false,
            payloadJSON: JSONSupport.data(RecordAdapter.notePayload(v1Note, highlightId: nil))
        ))

        var pullPass = 0
        var pushedNotes: [(baseVersion: Int, body: String?)] = []
        var serverConflictOpened = false

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                pullPass += 1
                if pullPass == 1 {
                    return jsonResponse(200, [
                        "serverId": "srv_1",
                        "cursor": 10,
                        "hasMore": false,
                        "changes": [[
                            "bookId": bookId, "kind": "note", "id": "n_1", "version": 2, "seq": 10, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "Phone v2", "ai": false, "scope": "passage", "extras": [:]],
                        ]],
                    ])
                } else if pullPass == 2 {
                    return jsonResponse(200, [
                        "serverId": "srv_1",
                        "cursor": 11,
                        "hasMore": false,
                        "changes": [[
                            "bookId": bookId, "kind": "note", "id": "n_1", "version": 3, "seq": 11, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "Phone v3", "ai": false, "scope": "passage", "extras": [:]],
                        ]],
                    ])
                }
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 11, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                var results: [[String: Any]] = []
                for c in changes {
                    let cid = c["changeId"] as? String ?? ""
                    let kind = c["kind"] as? String ?? ""
                    let base = c["baseVersion"] as? Int ?? -1
                    if kind == "note" {
                        let noteBody = (c["payload"] as? [String: Any])?["body"] as? String
                        pushedNotes.append((base, noteBody))
                        // Server head is v3: only baseVersion < 3 opens a conflict!
                        if base < 3 {
                            serverConflictOpened = true
                            results.append(["changeId": cid, "status": "conflict", "conflictId": "cf_pinned"])
                        } else {
                            results.append(["changeId": cid, "status": "applied", "version": base + 1])
                        }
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

        func makeSnapshot(note: NoteEntry) -> BookSyncSnapshot {
            BookSyncSnapshot(
                fileURL: bookURL,
                sha256: "sha256:\(sha)",
                fileSize: bookBytes.count,
                format: "pdf",
                title: "Book",
                docId: nil,
                highlights: [],
                notes: [note],
                words: [],
                locator: .pdf(page: 1)
            )
        }

        // Pass 1: editor is open on n_1 (still v1); sync pulls Phone v2 and projection is deferred.
        let baseline1 = SessionSyncBaseline(highlights: [], notes: [v1Note], words: [], store: engine.store, bookIds: [bookId])
        try await engine.sync(snapshot: makeSnapshot(note: v1Note))
        let plan1 = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: baseline1,
            liveHighlights: [],
            liveNotes: [v1Note],
            liveWords: [],
            activeEditingNoteIDs: ["n_1"]
        )
        XCTAssertEqual(plan1.deferredForActiveEditors.map(\.recordId), ["n_1"])
        XCTAssertTrue(pushedNotes.isEmpty)

        // Pass 2: another sync runs while editor stays open and n_1 is still unchanged; remote advances v2 -> v3.
        // Must NOT push a spurious revert of Phone v2 back to Original v1!
        try await engine.sync(snapshot: makeSnapshot(note: v1Note))
        XCTAssertTrue(pushedNotes.isEmpty, "Unchanged note with deferred remote v2 must not overwrite Phone v2 on subsequent sync: \(pushedNotes)")
        let plan2 = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: nil,
            liveHighlights: [],
            liveNotes: [v1Note],
            liveWords: [],
            activeEditingNoteIDs: ["n_1"]
        )
        XCTAssertEqual(plan2.deferredForActiveEditors.map(\.recordId), ["n_1"])

        // Pass 3: user's Mac draft flushes while the editor is STILL open, and another sync runs.
        // Must enqueue against pinned baseVersion 1 (NOT v2 or v3) so the server opens a conflict!
        let macDraft = NoteEntry(id: "n_1", page: 1, quote: "q", prefix: "", suffix: "", body: "Mac draft against v1")
        try await engine.sync(snapshot: makeSnapshot(note: macDraft))
        let pushed = try XCTUnwrap(pushedNotes.first, "Flushed Mac draft must be pushed")
        XCTAssertEqual(pushed.baseVersion, 1, "Mac draft edited against v1 must push with baseVersion 1, not pulled v2/v3")
        XCTAssertEqual(pushed.body, "Mac draft against v1")
        XCTAssertTrue(serverConflictOpened, "Server must open a conflict instead of silently replacing remote v3")
    }

    /// Remote delete arriving while a note editor is open:
    /// - Must stay deferred while the editor is open and not be resurrected by another sync pass.
    /// - Closing without editing projects the remote delete.
    /// - Editing the note (against v1) stages a conflict with baseVersion 1 instead of silently losing
    ///   the edit or resurrecting against v2.
    func testRemoteDeleteWhileDeferredHandlesEditedAndUneditedNotes() async throws {
        let (engine, transport, dir) = try makeMockServerAndEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookURL = dir.appendingPathComponent("book-del.pdf")
        let bookBytes = Data("pdf-bytes-del".utf8)
        try bookBytes.write(to: bookURL)
        let sha = SHA256.hex(bookBytes)
        let bookId = "book-del"
        engine.store.rememberBook(sha256: sha, bookId: bookId, format: "pdf", title: "Book", filename: "book-del.pdf", docId: nil, size: bookBytes.count, waitingForSpace: false)

        let n1 = NoteEntry(id: "n_edited", page: 1, quote: "q1", prefix: "", suffix: "", body: "Original 1")
        let n2 = NoteEntry(id: "n_untouched", page: 2, quote: "q2", prefix: "", suffix: "", body: "Original 2")
        for n in [n1, n2] {
            engine.store.upsertRecord(LocalRecordState(
                bookId: bookId,
                kind: .note,
                recordId: n.id,
                serverVersion: 1,
                dirty: false,
                deleted: false,
                payloadJSON: JSONSupport.data(RecordAdapter.notePayload(n, highlightId: nil))
            ))
        }

        var pulled = false
        var pushedNotes: [(id: String, baseVersion: Int, deleted: Bool, body: String?)] = []
        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                if !pulled {
                    pulled = true
                    return jsonResponse(200, [
                        "serverId": "srv_1",
                        "cursor": 20,
                        "hasMore": false,
                        "changes": [
                            ["bookId": bookId, "kind": "note", "id": "n_edited", "version": 2, "seq": 19, "deviceId": "dev-phone", "deleted": true],
                            ["bookId": bookId, "kind": "note", "id": "n_untouched", "version": 2, "seq": 20, "deviceId": "dev-phone", "deleted": true],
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
                    let kind = c["kind"] as? String ?? ""
                    let rid = c["id"] as? String ?? ""
                    let base = c["baseVersion"] as? Int ?? -1
                    let del = c["deleted"] as? Bool ?? false
                    if kind == "note" {
                        let noteBody = (c["payload"] as? [String: Any])?["body"] as? String
                        pushedNotes.append((rid, base, del, noteBody))
                        results.append(["changeId": cid, "status": base < 2 ? "conflict" : "applied", "conflictId": "cf_del"])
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

        let snapOriginal = BookSyncSnapshot(fileURL: bookURL, sha256: "sha256:\(sha)", fileSize: bookBytes.count, format: "pdf", title: "Book", docId: nil, highlights: [], notes: [n1, n2], words: [], locator: .pdf(page: 1))
        try await engine.sync(snapshot: snapOriginal)

        // Both remote deletes deferred while editors are open.
        let deferred = engine.planSessionProjection(bookIds: [bookId], baseline: nil, liveHighlights: [], liveNotes: [n1, n2], liveWords: [], activeEditingNoteIDs: ["n_edited", "n_untouched"])
        XCTAssertEqual(Set(deferred.deferredForActiveEditors.map(\.recordId)), ["n_edited", "n_untouched"])

        // Another sync runs while editors stay open and unchanged: neither note should be pushed/resurrected!
        try await engine.sync(snapshot: snapOriginal)
        XCTAssertTrue(pushedNotes.isEmpty, "Unchanged notes deferred against remote delete must not resurrect on next sync")

        // User closes editors: n_edited has a local edit; n_untouched was not edited.
        let n1Edited = NoteEntry(id: "n_edited", page: 1, quote: "q1", prefix: "", suffix: "", body: "Mac edit vs remote delete")
        let afterClose = engine.planSessionProjection(bookIds: [bookId], baseline: nil, liveHighlights: [], liveNotes: [n1Edited, n2], liveWords: [], activeEditingNoteIDs: [])
        XCTAssertEqual(afterClose.recordsToProject.map(\.recordId), ["n_untouched"])
        XCTAssertEqual(afterClose.recordsToProject.first?.deleted, true)
        XCTAssertEqual(afterClose.stagedConflictRecordIds, ["n_edited"])
        XCTAssertTrue(afterClose.needsFollowUpSync)

        let outbox = try XCTUnwrap(engine.store.outbox().first { $0.recordId == "n_edited" })
        XCTAssertEqual(outbox.baseVersion, 1, "Edit against remote delete must stage with pinned baseVersion 1")
        XCTAssertFalse(outbox.deleted)

        try await engine.sync()
        XCTAssertEqual(pushedNotes.count, 1)
        XCTAssertEqual(pushedNotes.first?.id, "n_edited")
        XCTAssertEqual(pushedNotes.first?.baseVersion, 1)
    }

    /// App quit / crash + relaunch with an editor open: the pinned pre-projection baseline must
    /// survive in SQLite so relaunching with zero in-memory state (`baseline: nil`) neither
    /// overwrites a locally saved draft nor replaces remote v2 without conflict.
    func testAppQuitAndRelaunchPreservesPinnedBaselineDurablyInSQLite() async throws {
        let (engine1, transport1, dir) = try makeMockServerAndEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-relaunch"
        let n1 = NoteEntry(id: "n_quit_edit", page: 1, quote: "q1", prefix: "", suffix: "", body: "Original 1")
        let n2 = NoteEntry(id: "n_quit_clean", page: 2, quote: "q2", prefix: "", suffix: "", body: "Original 2")
        for n in [n1, n2] {
            engine1.store.upsertRecord(LocalRecordState(
                bookId: bookId,
                kind: .note,
                recordId: n.id,
                serverVersion: 1,
                dirty: false,
                deleted: false,
                payloadJSON: JSONSupport.data(RecordAdapter.notePayload(n, highlightId: nil))
            ))
        }

        transport1.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, [
                    "serverId": "srv_1",
                    "cursor": 30,
                    "hasMore": false,
                    "changes": [
                        [
                            "bookId": bookId, "kind": "note", "id": "n_quit_edit", "version": 2, "seq": 29, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["quote": "q1", "prefix": "", "suffix": "", "body": "Phone v2", "ai": false, "scope": "passage", "extras": [:]],
                        ],
                        [
                            "bookId": bookId, "kind": "note", "id": "n_quit_clean", "version": 2, "seq": 30, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["quote": "q2", "prefix": "", "suffix": "", "body": "Phone v2 clean", "ai": false, "scope": "passage", "extras": [:]],
                        ],
                    ],
                ])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        // Before quit: pull v2 while both editors are open, deferring projection.
        try await engine1.sync()
        let deferred = engine1.planSessionProjection(bookIds: [bookId], baseline: nil, liveHighlights: [], liveNotes: [n1, n2], liveWords: [], activeEditingNoteIDs: ["n_quit_edit", "n_quit_clean"])
        XCTAssertEqual(Set(deferred.deferredForActiveEditors.map(\.recordId)), ["n_quit_edit", "n_quit_clean"])

        // Simulate app quit (notes.md flushed n_quit_edit = "Mac saved before quit", n_quit_clean unchanged)
        // and fresh process relaunch with a brand-new SyncEngine pointing at the same SQLite directory.
        let transport2 = MockTransport()
        let credentials2 = InMemoryCredentialStore()
        try credentials2.save(account: SyncKeychainAccount.credential, secret: "cred")
        let config2 = SyncClientConfiguration(baseURL: URL(string: "http://127.0.0.1:8789/v1/reader")!, loopbackLogin: "arturo@local", deviceName: "Mac", appVersion: "1.0")
        let engine2 = try SyncEngine(directory: dir, configuration: config2, credentials: credentials2, transport: transport2)
        engine2.http.credential = "cred"

        let n1SavedOnQuit = NoteEntry(id: "n_quit_edit", page: 1, quote: "q1", prefix: "", suffix: "", body: "Mac saved before quit")
        let relaunchPlan = engine2.planSessionProjection(
            bookIds: [bookId],
            baseline: nil,
            liveHighlights: [],
            liveNotes: [n1SavedOnQuit, n2],
            liveWords: [],
            activeEditingNoteIDs: []
        )

        // n_quit_clean (untouched) must receive Phone v2; n_quit_edit (edited before quit) must NOT be overwritten
        // and must stage against durable baseVersion 1!
        XCTAssertEqual(relaunchPlan.recordsToProject.map(\.recordId), ["n_quit_clean"])
        XCTAssertEqual(relaunchPlan.stagedConflictRecordIds, ["n_quit_edit"])
        XCTAssertTrue(relaunchPlan.needsFollowUpSync)
        let outbox = try XCTUnwrap(engine2.store.outbox().first { $0.recordId == "n_quit_edit" })
        XCTAssertEqual(outbox.baseVersion, 1, "Relaunch must recover pinned baseVersion 1 durably from SQLite")
    }

    /// Book close / graceful app quit calls `stageDeferredSessionMutations` synchronously after
    /// flushing open note editors: edited deferred notes stage immediately into the durable outbox
    /// at their pinned baseVersion (so relaunch pushes them even before reopening the book), while
    /// untouched deferred notes remain queued to project when the book is next opened.
    func testBookCloseAndGracefulQuitStageDeferredEditsAtPinnedBaseVersion() async throws {
        let (engine1, transport1, dir) = try makeMockServerAndEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-close"
        let nEdit = NoteEntry(id: "n_close_edit", page: 1, quote: "q1", prefix: "", suffix: "", body: "v1 edit")
        let nClean = NoteEntry(id: "n_close_clean", page: 2, quote: "q2", prefix: "", suffix: "", body: "v1 clean")
        for n in [nEdit, nClean] {
            engine1.store.upsertRecord(LocalRecordState(
                bookId: bookId,
                kind: .note,
                recordId: n.id,
                serverVersion: 1,
                dirty: false,
                deleted: false,
                payloadJSON: JSONSupport.data(RecordAdapter.notePayload(n, highlightId: nil))
            ))
        }

        transport1.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, [
                    "serverId": "srv_1",
                    "cursor": 40,
                    "hasMore": false,
                    "changes": [
                        [
                            "bookId": bookId, "kind": "note", "id": "n_close_edit", "version": 2, "seq": 39, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["quote": "q1", "prefix": "", "suffix": "", "body": "Phone v2", "ai": false, "scope": "passage", "extras": [:]],
                        ],
                        [
                            "bookId": bookId, "kind": "note", "id": "n_close_clean", "version": 2, "seq": 40, "deviceId": "dev-phone", "deleted": true,
                        ],
                    ],
                ])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine1.sync()
        _ = engine1.planSessionProjection(bookIds: [bookId], baseline: nil, liveHighlights: [], liveNotes: [nEdit, nClean], liveWords: [], activeEditingNoteIDs: ["n_close_edit", "n_close_clean"])

        // User closes book / quits app with n_close_edit flushed to "Mac closed edit" and n_close_clean unchanged.
        let nEditFlushed = NoteEntry(id: "n_close_edit", page: 1, quote: "q1", prefix: "", suffix: "", body: "Mac closed edit")
        let staged = engine1.stageDeferredSessionMutations(
            bookIds: [bookId],
            baseline: nil,
            liveHighlights: [],
            liveNotes: [nEditFlushed, nClean],
            liveWords: []
        )
        XCTAssertEqual(staged, ["n_close_edit"])

        // Relaunch: fresh engine syncs BEFORE reopening the book -> n_close_edit pushes with baseVersion 1!
        let transport2 = MockTransport()
        var pushed: [(id: String, baseVersion: Int, body: String?)] = []
        transport2.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                var results: [[String: Any]] = []
                for c in changes {
                    let cid = c["changeId"] as? String ?? ""
                    let rid = c["id"] as? String ?? ""
                    let base = c["baseVersion"] as? Int ?? -1
                    let noteBody = (c["payload"] as? [String: Any])?["body"] as? String
                    pushed.append((rid, base, noteBody))
                    results.append(["changeId": cid, "status": base < 2 ? "conflict" : "applied", "conflictId": "cf_close"])
                }
                return jsonResponse(200, ["results": results])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 40, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }
        let credentials2 = InMemoryCredentialStore()
        try credentials2.save(account: SyncKeychainAccount.credential, secret: "cred")
        let config2 = SyncClientConfiguration(baseURL: URL(string: "http://127.0.0.1:8789/v1/reader")!, loopbackLogin: "arturo@local", deviceName: "Mac", appVersion: "1.0")
        let engine2 = try SyncEngine(directory: dir, configuration: config2, credentials: credentials2, transport: transport2)
        engine2.http.credential = "cred"

        try await engine2.sync()
        XCTAssertEqual(pushed.count, 1)
        XCTAssertEqual(pushed.first?.id, "n_close_edit")
        XCTAssertEqual(pushed.first?.baseVersion, 1)
        XCTAssertEqual(pushed.first?.body, "Mac closed edit")

        // When the book is later reopened, untouched n_close_clean STILL projects its deferred remote delete!
        let reopenPlan = engine2.planSessionProjection(bookIds: [bookId], baseline: nil, liveHighlights: [], liveNotes: [nEditFlushed, nClean], liveWords: [])
        XCTAssertEqual(reopenPlan.recordsToProject.map(\.recordId), ["n_close_clean"])
        XCTAssertEqual(reopenPlan.recordsToProject.first?.deleted, true)
    }

    // MARK: - Legacy origin/main schema upgrade tests

    /// Creates a `sync.sqlite` database using the exact schema from `origin/main` (before
    /// `projected_version`, `projected_deleted`, and `projected_payload` existed), then runs
    /// `seed` SQL statements against it before closing the handle.
    private func createLegacyOriginMainDatabase(
        in dir: URL,
        extraDDL: [String] = [],
        seedSQL: [String] = []
    ) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("sync.sqlite").path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let handle = db else {
            if let db { sqlite3_close(db) }
            XCTFail("Failed to create legacy sync.sqlite")
            return
        }
        defer { sqlite3_close(handle) }

        func run(_ sql: String) throws {
            var errMsg: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(handle, sql, nil, nil, &errMsg) != SQLITE_OK {
                let message = errMsg.map { String(cString: $0) } ?? "sqlite error"
                sqlite3_free(errMsg)
                throw NSError(domain: "LegacyDB", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(message) in: \(sql)"])
            }
        }

        // Exact origin/main schema (no projected_version, projected_deleted, projected_payload).
        try run("PRAGMA journal_mode=WAL;")
        try run("PRAGMA synchronous=FULL;")
        try run("""
        CREATE TABLE meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """)
        try run("""
        CREATE TABLE records (
            book_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            id TEXT NOT NULL,
            server_version INTEGER NOT NULL DEFAULT 0,
            dirty INTEGER NOT NULL DEFAULT 0,
            deleted INTEGER NOT NULL DEFAULT 0,
            payload TEXT,
            seq INTEGER,
            device_id TEXT,
            pending_projection INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (book_id, kind, id)
        );
        """)
        try run("""
        CREATE TABLE outbox (
            change_id TEXT PRIMARY KEY,
            batch_id TEXT NOT NULL,
            book_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            id TEXT NOT NULL,
            base_version INTEGER NOT NULL,
            deleted INTEGER NOT NULL,
            payload TEXT,
            client_time TEXT NOT NULL
        );
        """)
        try run("""
        CREATE TABLE books (
            sha256 TEXT PRIMARY KEY,
            book_id TEXT,
            format TEXT,
            title TEXT,
            filename TEXT,
            doc_id TEXT,
            size INTEGER,
            waiting_for_space INTEGER NOT NULL DEFAULT 0,
            file_path TEXT
        );
        """)
        try run("""
        CREATE TABLE conflicts (
            conflict_id TEXT PRIMARY KEY,
            book_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            record_id TEXT NOT NULL,
            base_version INTEGER NOT NULL,
            json TEXT NOT NULL
        );
        """)
        try run("CREATE INDEX idx_outbox_key ON outbox(book_id, kind, id);")
        try run("CREATE INDEX idx_books_book_id ON books(book_id);")
        try run("CREATE INDEX idx_books_waiting ON books(waiting_for_space);")
        try run("CREATE INDEX idx_conflicts_record ON conflicts(book_id, kind, record_id);")
        try run("CREATE INDEX idx_records_pending ON records(book_id, pending_projection) WHERE pending_projection = 1;")
        try run("INSERT INTO meta(key, value) VALUES ('serverId', 'srv_1'), ('cursor', '20'), ('deviceId', 'dev-mac');")

        for ddl in extraDDL { try run(ddl) }
        for sql in seedSQL { try run(sql) }
    }

    private func sqlLiteral(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private func encodedNoteJSON(_ note: NoteEntry) -> String {
        let data = JSONSupport.data(RecordAdapter.notePayload(note, highlightId: nil))
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private func openMigratedEngine(in dir: URL, transport: MockTransport) throws -> SyncEngine {
        let credentials = InMemoryCredentialStore()
        try credentials.save(account: SyncKeychainAccount.credential, secret: "cred")
        let config = SyncClientConfiguration(
            baseURL: URL(string: "http://127.0.0.1:8789/v1/reader")!,
            loopbackLogin: "arturo@local",
            deviceName: "Mac",
            appVersion: "1.0"
        )
        let engine = try SyncEngine(directory: dir, configuration: config, credentials: credentials, transport: transport)
        engine.http.credential = "cred"
        return engine
    }

    /// QA P1 reproduction: upgrading an `origin/main`-schema database that holds a pending v2
    /// remote note (no `projected_*` columns) must NEVER overwrite a differing saved Mac draft
    /// on reopen or silently push against v2 on the next sync — it must keep both via a conflict.
    func testLegacySchemaPendingNoteDoesNotOverwriteDifferingLocalDraftAndStagesConflict() async throws {
        let bookId = "book-legacy-upgrade"
        let remoteV2 = NoteEntry(id: "n_legacy", page: 1, quote: "q", prefix: "", suffix: "", body: "Phone v2 remote")
        let brandNewRemote = NoteEntry(id: "n_brand_new", page: 2, quote: "q2", prefix: "", suffix: "", body: "Brand new from phone")
        let macDraft = NoteEntry(id: "n_legacy", page: 1, quote: "q", prefix: "", suffix: "", body: "Mac saved draft")

        // Path 1: Reopen -> planSessionProjection(baseline: nil) (exact SyncController.register flow).
        let dir1 = FileManager.default.temporaryDirectory.appendingPathComponent("reader-legacy-plan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir1) }

        try createLegacyOriginMainDatabase(
            in: dir1,
            seedSQL: [
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_legacy', 2, 0, 0, \(sqlLiteral(encodedNoteJSON(remoteV2))), 19, 'dev-phone', 1);
                """,
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_brand_new', 1, 0, 0, \(sqlLiteral(encodedNoteJSON(brandNewRemote))), 20, 'dev-phone', 1);
                """,
            ]
        )

        var pushedNotes: [(id: String, baseVersion: Int, body: String?)] = []
        var serverConflictOpened = false
        let transport1 = MockTransport()
        transport1.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 20, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                var results: [[String: Any]] = []
                for c in changes {
                    let cid = c["changeId"] as? String ?? ""
                    let kind = c["kind"] as? String ?? ""
                    let rid = c["id"] as? String ?? ""
                    let base = c["baseVersion"] as? Int ?? -1
                    if kind == "note" {
                        let noteBody = (c["payload"] as? [String: Any])?["body"] as? String
                        pushedNotes.append((rid, base, noteBody))
                        if base < 2 {
                            serverConflictOpened = true
                            results.append(["changeId": cid, "status": "conflict", "conflictId": "cf_legacy"])
                        } else {
                            results.append(["changeId": cid, "status": "applied", "version": base + 1])
                        }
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

        let engine1 = try openMigratedEngine(in: dir1, transport: transport1)
        let migratedRow = try XCTUnwrap(engine1.store.record(bookId: bookId, kind: .note, recordId: "n_legacy"))
        XCTAssertTrue(migratedRow.pendingProjection)
        XCTAssertNil(migratedRow.projectedVersion, "Legacy pending row must have unknown (nil) projected baseline after migration")

        let plan = engine1.planSessionProjection(
            bookIds: [bookId],
            baseline: nil,
            liveHighlights: [],
            liveNotes: [macDraft],
            liveWords: [],
            activeEditingNoteIDs: []
        )

        // Brand-new remote note projects cleanly; differing local Mac draft MUST NOT be overwritten!
        XCTAssertEqual(plan.recordsToProject.map(\.recordId), ["n_brand_new"])
        XCTAssertEqual(plan.stagedConflictRecordIds, ["n_legacy"])
        XCTAssertTrue(plan.needsFollowUpSync)

        let outbox = try XCTUnwrap(engine1.store.outbox().first { $0.recordId == "n_legacy" })
        XCTAssertEqual(outbox.baseVersion, 0, "Unknown-baseline conflict must stage at baseVersion 0 so server opens conflict")
        XCTAssertFalse(outbox.deleted)

        try await engine1.sync()
        let pushed = try XCTUnwrap(pushedNotes.first { $0.id == "n_legacy" })
        XCTAssertEqual(pushed.baseVersion, 0)
        XCTAssertEqual(pushed.body, "Mac saved draft")
        XCTAssertTrue(serverConflictOpened, "Server must open a conflict keeping both Phone v2 and Mac saved draft")

        // Path 2: Sync with snapshot runs BEFORE planSessionProjection (enqueueLocalRecords path)
        // AND a remote v3 arrives on top of the legacy pending v2 row before projection.
        let dir2 = FileManager.default.temporaryDirectory.appendingPathComponent("reader-legacy-enqueue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir2) }
        let bookURL = dir2.appendingPathComponent("book.pdf")
        let bookBytes = Data("legacy-pdf-bytes".utf8)
        let sha = SHA256.hex(bookBytes)

        try createLegacyOriginMainDatabase(
            in: dir2,
            seedSQL: [
                """
                INSERT INTO books(sha256, book_id, format, title, filename, size, waiting_for_space)
                VALUES ('\(sha)', '\(bookId)', 'pdf', 'Book', 'book.pdf', \(bookBytes.count), 0);
                """,
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_legacy', 2, 0, 0, \(sqlLiteral(encodedNoteJSON(remoteV2))), 19, 'dev-phone', 1);
                """,
            ]
        )
        try bookBytes.write(to: bookURL)

        var pushedEnqueue: [(id: String, baseVersion: Int, body: String?)] = []
        let transport2 = MockTransport()
        transport2.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 20, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                var results: [[String: Any]] = []
                for c in changes {
                    let cid = c["changeId"] as? String ?? ""
                    let kind = c["kind"] as? String ?? ""
                    let rid = c["id"] as? String ?? ""
                    let base = c["baseVersion"] as? Int ?? -1
                    if kind == "note" {
                        let noteBody = (c["payload"] as? [String: Any])?["body"] as? String
                        pushedEnqueue.append((rid, base, noteBody))
                        results.append(["changeId": cid, "status": base < 2 ? "conflict" : "applied", "conflictId": "cf_enqueue"])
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

        let engine2 = try openMigratedEngine(in: dir2, transport: transport2)
        // First simulate a remote v3 pull arriving before projection: must keep baseline unknown (nil),
        // never fabricate projectedVersion = 2 from the unprojected legacy v2 row.
        let remoteV3 = NoteEntry(id: "n_legacy", page: 1, quote: "q", prefix: "", suffix: "", body: "Phone v3 remote")
        engine2.store.recordPulled(
            RecordEnvelope(
                bookId: bookId,
                kind: .note,
                recordId: "n_legacy",
                version: 3,
                baseVersion: 2,
                deleted: false,
                deviceId: "dev-phone",
                changeId: nil,
                clientTime: nil,
                seq: 21,
                payload: RecordAdapter.notePayload(remoteV3, highlightId: nil),
                conflict: nil
            ),
            payloadJSON: JSONSupport.data(RecordAdapter.notePayload(remoteV3, highlightId: nil)),
            pendingProjection: true
        )
        XCTAssertNil(engine2.store.record(bookId: bookId, kind: .note, recordId: "n_legacy")?.projectedVersion)

        let snap = BookSyncSnapshot(
            fileURL: bookURL,
            sha256: "sha256:\(sha)",
            fileSize: bookBytes.count,
            format: "pdf",
            title: "Book",
            docId: nil,
            highlights: [],
            notes: [macDraft],
            words: [],
            locator: .pdf(page: 1)
        )
        try await engine2.sync(snapshot: snap)
        let enqueued = try XCTUnwrap(pushedEnqueue.first { $0.id == "n_legacy" })
        XCTAssertEqual(enqueued.baseVersion, 0, "Legacy unknown-baseline enqueue must use baseVersion 0, never pulled v2/v3")
        XCTAssertEqual(enqueued.body, "Mac saved draft")
    }

    /// Legacy pending remote delete (`pending_projection = 1, deleted = 1`, no `projected_*` columns):
    /// - If a live local entry exists, NEVER delete it; keep both via a conflict at baseVersion 0.
    /// - If local entry is already absent, acknowledge cleanly with no false conflict.
    func testLegacySchemaPendingRemoteDeleteProtectsLiveLocalAndAcksAbsentLocal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-legacy-del-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-legacy-del"
        let liveLocal = NoteEntry(id: "n_del_live", page: 1, quote: "q1", prefix: "", suffix: "", body: "Mac local surviving note")

        try createLegacyOriginMainDatabase(
            in: dir,
            seedSQL: [
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_del_live', 2, 0, 1, NULL, 19, 'dev-phone', 1);
                """,
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_del_absent', 2, 0, 1, NULL, 20, 'dev-phone', 1);
                """,
            ]
        )

        let engine = try openMigratedEngine(in: dir, transport: MockTransport())
        let plan = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: nil,
            liveHighlights: [],
            liveNotes: [liveLocal],
            liveWords: [],
            activeEditingNoteIDs: []
        )

        XCTAssertTrue(plan.recordsToProject.isEmpty, "Legacy pending remote delete must not delete a live local entry")
        XCTAssertEqual(plan.stagedConflictRecordIds, ["n_del_live"])
        XCTAssertTrue(plan.needsFollowUpSync)

        let outbox = engine.store.outbox()
        XCTAssertEqual(outbox.map(\.recordId), ["n_del_live"])
        XCTAssertEqual(outbox.first?.baseVersion, 0)
        XCTAssertEqual(outbox.first?.deleted, false)

        // n_del_absent converged (already absent locally) and must have been acknowledged cleanly.
        let absentRow = try XCTUnwrap(engine.store.record(bookId: bookId, kind: .note, recordId: "n_del_absent"))
        XCTAssertFalse(absentRow.pendingProjection)
        XCTAssertFalse(absentRow.dirty)

        // Also verify enqueueLocalRecords (`sync(snapshot:)`) on a legacy pending remote delete
        // stages at baseVersion 0 (edit-vs-delete conflict) rather than fast-forwarding at v2.
        let dir2 = FileManager.default.temporaryDirectory.appendingPathComponent("reader-legacy-del-enq-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir2) }
        let bookURL = dir2.appendingPathComponent("book.pdf")
        let bookBytes = Data("legacy-del-pdf".utf8)
        let sha = SHA256.hex(bookBytes)
        try createLegacyOriginMainDatabase(
            in: dir2,
            seedSQL: [
                """
                INSERT INTO books(sha256, book_id, format, title, filename, size, waiting_for_space)
                VALUES ('\(sha)', '\(bookId)', 'pdf', 'Book', 'book.pdf', \(bookBytes.count), 0);
                """,
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_del_live', 2, 0, 1, NULL, 19, 'dev-phone', 1);
                """,
            ]
        )
        try bookBytes.write(to: bookURL)

        var pushedDel: [(id: String, baseVersion: Int, deleted: Bool)] = []
        let transport2 = MockTransport()
        transport2.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 20, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                var results: [[String: Any]] = []
                for c in changes {
                    let cid = c["changeId"] as? String ?? ""
                    let kind = c["kind"] as? String ?? ""
                    let rid = c["id"] as? String ?? ""
                    let base = c["baseVersion"] as? Int ?? -1
                    let del = c["deleted"] as? Bool ?? false
                    if kind == "note" {
                        pushedDel.append((rid, base, del))
                        results.append(["changeId": cid, "status": base < 2 ? "conflict" : "applied", "conflictId": "cf_del_enq"])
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

        let engine2 = try openMigratedEngine(in: dir2, transport: transport2)
        let snap = BookSyncSnapshot(
            fileURL: bookURL,
            sha256: "sha256:\(sha)",
            fileSize: bookBytes.count,
            format: "pdf",
            title: "Book",
            docId: nil,
            highlights: [],
            notes: [liveLocal],
            words: [],
            locator: .pdf(page: 1)
        )
        try await engine2.sync(snapshot: snap)
        let pushed = try XCTUnwrap(pushedDel.first { $0.id == "n_del_live" })
        XCTAssertEqual(pushed.baseVersion, 0)
        XCTAssertFalse(pushed.deleted)
    }

    /// Legacy dirty rows (`dirty = 1`, with or without `pending_projection = 1`) must remain
    /// protected across migration, never projected over, and push with their original outbox baseVersion.
    func testLegacySchemaDirtyRowsRemainProtectedAndPreserveOutboxBaseVersion() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-legacy-dirty-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-legacy-dirty"
        let dirtyNote1 = NoteEntry(id: "n_dirty_1", page: 1, quote: "q1", prefix: "", suffix: "", body: "Mac dirty edit 1")
        let dirtyNote2 = NoteEntry(id: "n_dirty_2", page: 2, quote: "q2", prefix: "", suffix: "", body: "Mac dirty edit 2")

        try createLegacyOriginMainDatabase(
            in: dir,
            seedSQL: [
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_dirty_1', 1, 1, 0, \(sqlLiteral(encodedNoteJSON(dirtyNote1))), 10, 'dev-mac', 0);
                """,
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_dirty_2', 1, 1, 0, \(sqlLiteral(encodedNoteJSON(dirtyNote2))), 11, 'dev-mac', 1);
                """,
                """
                INSERT INTO outbox(change_id, batch_id, book_id, kind, id, base_version, deleted, payload, client_time)
                VALUES ('chg_1', 'batch_1', '\(bookId)', 'note', 'n_dirty_1', 1, 0, \(sqlLiteral(encodedNoteJSON(dirtyNote1))), '2026-11-29T00:00:00Z');
                """,
                """
                INSERT INTO outbox(change_id, batch_id, book_id, kind, id, base_version, deleted, payload, client_time)
                VALUES ('chg_2', 'batch_1', '\(bookId)', 'note', 'n_dirty_2', 1, 0, \(sqlLiteral(encodedNoteJSON(dirtyNote2))), '2026-11-29T00:00:00Z');
                """,
            ]
        )

        var pushed: [(id: String, baseVersion: Int)] = []
        let transport = MockTransport()
        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                var results: [[String: Any]] = []
                for c in changes {
                    let cid = c["changeId"] as? String ?? ""
                    let rid = c["id"] as? String ?? ""
                    let base = c["baseVersion"] as? Int ?? -1
                    pushed.append((rid, base))
                    results.append(["changeId": cid, "status": "conflict", "conflictId": "cf_\(rid)"])
                }
                return jsonResponse(200, ["results": results])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 20, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        let engine = try openMigratedEngine(in: dir, transport: transport)
        XCTAssertTrue(engine.store.pendingProjectionEnvelopes(forBookIds: [bookId]).isEmpty)

        let plan = engine.planSessionProjection(
            bookIds: [bookId],
            baseline: nil,
            liveHighlights: [],
            liveNotes: [dirtyNote1, dirtyNote2],
            liveWords: []
        )
        XCTAssertTrue(plan.recordsToProject.isEmpty)
        XCTAssertTrue(plan.stagedConflictRecordIds.isEmpty)

        try await engine.sync()
        XCTAssertEqual(Set(pushed.map(\.id)), ["n_dirty_1", "n_dirty_2"])
        XCTAssertTrue(pushed.allSatisfy { $0.baseVersion == 1 })
    }

    /// Legacy pending row whose payload is identical to the saved local entry must acknowledge
    /// cleanly with NO false conflict on both `planSessionProjection` and `enqueueLocalRecords`.
    func testLegacySchemaIdenticalLocalAndRemoteProducesNoFalseConflict() async throws {
        let bookId = "book-legacy-same"
        let sameNote = NoteEntry(id: "n_same", page: 1, quote: "q", prefix: "", suffix: "", body: "Identical text")

        // Path A: planSessionProjection
        let dir1 = FileManager.default.temporaryDirectory.appendingPathComponent("reader-legacy-same1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir1) }
        try createLegacyOriginMainDatabase(
            in: dir1,
            seedSQL: [
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_same', 2, 0, 0, \(sqlLiteral(encodedNoteJSON(sameNote))), 20, 'dev-phone', 1);
                """,
            ]
        )

        let engine1 = try openMigratedEngine(in: dir1, transport: MockTransport())
        let plan = engine1.planSessionProjection(
            bookIds: [bookId],
            baseline: nil,
            liveHighlights: [],
            liveNotes: [sameNote],
            liveWords: []
        )
        XCTAssertTrue(plan.recordsToProject.isEmpty)
        XCTAssertTrue(plan.stagedConflictRecordIds.isEmpty, "Identical local and remote must not stage a false conflict")
        XCTAssertFalse(plan.needsFollowUpSync)
        XCTAssertTrue(engine1.store.outbox().isEmpty)
        XCTAssertEqual(engine1.store.record(bookId: bookId, kind: .note, recordId: "n_same")?.pendingProjection, false)

        // Path B: enqueueLocalRecords via sync(snapshot:)
        let dir2 = FileManager.default.temporaryDirectory.appendingPathComponent("reader-legacy-same2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir2) }
        let bookURL = dir2.appendingPathComponent("book.pdf")
        let bookBytes = Data("same-pdf-bytes".utf8)
        let sha = SHA256.hex(bookBytes)
        try createLegacyOriginMainDatabase(
            in: dir2,
            seedSQL: [
                """
                INSERT INTO books(sha256, book_id, format, title, filename, size, waiting_for_space)
                VALUES ('\(sha)', '\(bookId)', 'pdf', 'Book', 'book.pdf', \(bookBytes.count), 0);
                """,
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection)
                VALUES ('\(bookId)', 'note', 'n_same', 2, 0, 0, \(sqlLiteral(encodedNoteJSON(sameNote))), 20, 'dev-phone', 1);
                """,
            ]
        )
        try bookBytes.write(to: bookURL)

        var pushedNotes: [String] = []
        let transport2 = MockTransport()
        transport2.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 20, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                var results: [[String: Any]] = []
                for c in changes {
                    let cid = c["changeId"] as? String ?? ""
                    let kind = c["kind"] as? String ?? ""
                    let rid = c["id"] as? String ?? ""
                    let base = c["baseVersion"] as? Int ?? 0
                    if kind == "note" { pushedNotes.append(rid) }
                    results.append(["changeId": cid, "status": "applied", "version": base + 1])
                }
                return jsonResponse(200, ["results": results])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        let engine2 = try openMigratedEngine(in: dir2, transport: transport2)
        let snap = BookSyncSnapshot(
            fileURL: bookURL,
            sha256: "sha256:\(sha)",
            fileSize: bookBytes.count,
            format: "pdf",
            title: "Book",
            docId: nil,
            highlights: [],
            notes: [sameNote],
            words: [],
            locator: .pdf(page: 1)
        )
        try await engine2.sync(snapshot: snap)
        XCTAssertTrue(pushedNotes.isEmpty, "Identical local/remote must clear pendingProjection without pushing a conflict")
        XCTAssertEqual(engine2.store.record(bookId: bookId, kind: .note, recordId: "n_same")?.pendingProjection, false)
    }

    /// Simulates a crash midway through schema migration (only 1 or 2 of the 3 `projected_*`
    /// columns present on disk, and even a partially populated `projected_version` with NULL
    /// `projected_deleted`). Reopening must complete migration idempotently and still preserve
    /// differing local entries via conflict.
    func testMidMigrationCrashPartialColumnsRecoversAndProtectsDifferingLocalDraft() async throws {
        let bookId = "book-mid-crash"
        let remoteV2 = NoteEntry(id: "n_crash", page: 1, quote: "q", prefix: "", suffix: "", body: "Phone v2")
        let macDraft = NoteEntry(id: "n_crash", page: 1, quote: "q", prefix: "", suffix: "", body: "Mac saved draft")

        // Crash state A: crashed after adding ONLY `projected_version`.
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent("reader-crash-a-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dirA) }
        try createLegacyOriginMainDatabase(
            in: dirA,
            extraDDL: ["ALTER TABLE records ADD COLUMN projected_version INTEGER;"],
            seedSQL: [
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection, projected_version)
                VALUES ('\(bookId)', 'note', 'n_crash', 2, 0, 0, \(sqlLiteral(encodedNoteJSON(remoteV2))), 20, 'dev-phone', 1, NULL);
                """,
            ]
        )

        let engineA = try openMigratedEngine(in: dirA, transport: MockTransport())
        let planA = engineA.planSessionProjection(
            bookIds: [bookId],
            baseline: nil,
            liveHighlights: [],
            liveNotes: [macDraft],
            liveWords: []
        )
        XCTAssertTrue(planA.recordsToProject.isEmpty, "Partial migration crash (1/3 columns) must not overwrite differing Mac draft")
        XCTAssertEqual(planA.stagedConflictRecordIds, ["n_crash"])
        XCTAssertEqual(engineA.store.outbox().first?.baseVersion, 0)

        // Crash state B: crashed after adding `projected_version` + `projected_deleted` (missing `projected_payload`),
        // with an incomplete row where `projected_version` was set but `projected_deleted` is NULL.
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent("reader-crash-b-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dirB) }
        try createLegacyOriginMainDatabase(
            in: dirB,
            extraDDL: [
                "ALTER TABLE records ADD COLUMN projected_version INTEGER;",
                "ALTER TABLE records ADD COLUMN projected_deleted INTEGER;",
            ],
            seedSQL: [
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection, projected_version, projected_deleted)
                VALUES ('\(bookId)', 'note', 'n_crash', 2, 0, 0, \(sqlLiteral(encodedNoteJSON(remoteV2))), 20, 'dev-phone', 1, 1, NULL);
                """,
            ]
        )

        let engineB = try openMigratedEngine(in: dirB, transport: MockTransport())
        // Reopening a second time must be completely idempotent.
        let engineB2 = try openMigratedEngine(in: dirB, transport: MockTransport())
        // Also pass a non-nil baseline captured AFTER upgrade to prove unknown-baseline protection
        // takes precedence over a post-upgrade in-memory baseline.
        let postUpgradeBaseline = SessionSyncBaseline(
            highlights: [],
            notes: [macDraft],
            words: [],
            store: engineB2.store,
            bookIds: [bookId]
        )
        let planB = engineB2.planSessionProjection(
            bookIds: [bookId],
            baseline: postUpgradeBaseline,
            liveHighlights: [],
            liveNotes: [macDraft],
            liveWords: []
        )
        XCTAssertTrue(planB.recordsToProject.isEmpty, "Partial migration crash (2/3 columns / incomplete baseline) must not overwrite differing Mac draft")
        XCTAssertEqual(planB.stagedConflictRecordIds, ["n_crash"])
        XCTAssertEqual(engineB2.store.outbox().first?.baseVersion, 0)
        _ = engineB
    }
}
