import Foundation
import XCTest
import ReaderCore
@testable import ReaderSync

/// SyncEngine state-machine invariant tests built directly on `MockTransport`.
/// Covers outbox coalescing, dirty-record pull protection, cursor monotonicity & serverId reset,
/// disk-full blob isolation, dropped push + transient 503 idempotency, conflict resolution version
/// advancement, peer conflict clearing, and mid-pull serverId rotation termination.
final class FormalSyncHarnessTests: XCTestCase {
    private func makePairedEngine() throws -> (engine: SyncEngine, transport: MockTransport, dir: URL) {
        let transport = MockTransport()
        let (engine, credentials, dir) = try makeEngine(transport: transport)
        try credentials.save(account: SyncKeychainAccount.credential, secret: "cred")
        engine.http.credential = "cred"
        return (engine, transport, dir)
    }

    private func enqueueEdit(
        on engine: SyncEngine,
        bookId: String,
        kind: RecordKind = .note,
        recordId: String,
        body: String,
        deleted: Bool = false
    ) {
        let payload = RecordAdapter.notePayload(
            NoteEntry(id: recordId, page: 1, quote: "q", body: body),
            highlightId: nil
        )
        let data = payload.canonicalJSONData()
        let existing = engine.store.record(bookId: bookId, kind: kind, recordId: recordId)
        let baseVersion = existing?.serverVersion ?? 0
        engine.store.upsertRecord(LocalRecordState(
            bookId: bookId,
            kind: kind,
            recordId: recordId,
            serverVersion: baseVersion,
            dirty: true,
            deleted: deleted,
            payloadJSON: data
        ))
        engine.store.enqueue(OutboxItem(
            changeId: "c_\(UUID().uuidString.prefix(8))",
            batchId: "b_\(UUID().uuidString.prefix(8))",
            bookId: bookId,
            kind: kind,
            recordId: recordId,
            baseVersion: baseVersion,
            deleted: deleted,
            payloadJSON: data,
            clientTime: "2026-11-28T00:00:00Z"
        ))
    }

    private func noteBody(_ data: Data?) -> String? {
        guard let data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["body"] as? String
    }

    // MARK: 1. Outbox Single-Entry-Per-Key Invariant

    func testOutboxHasAtMostOneItemPerRecordAcrossOfflineEdits() async throws {
        let (engine, transport, dir) = try makePairedEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookData = Data("outbox-book".utf8)
        let sha = SHA256.hex(bookData)
        let bookId = "sha256:\(sha)"
        engine.store.rememberBook(
            sha256: sha, bookId: bookId, format: "pdf", title: "Outbox",
            filename: "outbox.pdf", docId: "doc_ob", size: bookData.count, waitingForSpace: false
        )
        let recordIds = ["n_0", "n_1", "n_2", "n_3"]
        var offline = true
        var pushedById: [String: (body: String?, deleted: Bool)] = [:]

        transport.handler = { request in
            if offline { throw SyncAPIError.network("offline") }
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/books"), request.httpMethod == "POST" {
                return jsonResponse(200, ["status": "existing", "bookId": bookId])
            }
            if path.contains("/v1/blobs/"), request.httpMethod == "HEAD" {
                return SyncHTTPResponse(status: 200, headers: ["Upload-Offset": "\(bookData.count)", "Upload-Complete": "true"], data: Data())
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                var results: [[String: Any]] = []
                for (idx, ch) in changes.enumerated() {
                    if ch["kind"] as? String == "note", let rid = ch["id"] as? String {
                        let payload = ch["payload"] as? [String: Any]
                        let del = ch["deleted"] as? Bool ?? false
                        pushedById[rid] = (payload?["body"] as? String, del)
                    }
                    results.append([
                        "changeId": ch["changeId"] as? String ?? "c\(idx)",
                        "status": "applied",
                        "version": (ch["baseVersion"] as? Int ?? 0) + 1,
                        "seq": idx + 1,
                    ])
                }
                return jsonResponse(200, ["batchId": body["batchId"] as? String ?? "b", "seq": changes.count, "results": results])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": pushedById.count, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        // Edit the 4 notes repeatedly through SyncEngine while offline; outbox must coalesce per key.
        var latestBody: [String: String] = [:]
        for step in 0..<24 {
            let rid = recordIds[step % recordIds.count]
            latestBody[rid] = "edit_\(step)"
            let notes = latestBody.sorted { $0.key < $1.key }.map {
                NoteEntry(id: $0.key, page: 1, quote: "q", body: $0.value)
            }
            let snap = BookSyncSnapshot(
                fileURL: URL(fileURLWithPath: "/tmp/outbox.pdf"),
                fileData: bookData, format: "pdf", title: "Outbox", docId: "doc_ob",
                highlights: [], notes: notes, words: [], locator: .pdf(page: 1)
            )
            _ = try? await engine.sync(snapshot: snap)
            let outbox = engine.store.outbox()
            let uniqueKeys = Set(outbox.map { "\($0.bookId)|\($0.kind.rawValue)|\($0.recordId)" })
            XCTAssertEqual(uniqueKeys.count, outbox.count, "outbox must hold at most one entry per record key")
            XCTAssertLessThanOrEqual(outbox.filter { $0.kind == .note }.count, recordIds.count)
        }

        offline = false
        try await engine.sync()
        XCTAssertTrue(engine.store.outbox().isEmpty)
        for (rid, body) in latestBody {
            XCTAssertEqual(pushedById[rid]?.deleted, false)
            XCTAssertEqual(pushedById[rid]?.body, body)
        }
    }

    // MARK: 2. Pull Never Overwrites Locally Dirty Record

    func testPullNeverOverwritesLocallyDirtyRecord() async throws {
        let (engine, transport, dir) = try makePairedEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-dirty"
        for rid in ["n_dirty", "n_clean"] {
            let payload = RecordAdapter.notePayload(NoteEntry(id: rid, page: 1, quote: "q", body: "base"), highlightId: nil)
            engine.store.upsertRecord(LocalRecordState(
                bookId: bookId, kind: .note, recordId: rid,
                serverVersion: 1, dirty: false, deleted: false,
                payloadJSON: payload.canonicalJSONData()
            ))
        }

        // Inject a local dirty edit right as GET /v1/changes arrives (between push and pull).
        var injectedDirty = false
        transport.handler = { [self] request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                if !injectedDirty {
                    injectedDirty = true
                    self.enqueueEdit(on: engine, bookId: bookId, recordId: "n_dirty", body: "local_unpushed")
                }
                return jsonResponse(200, [
                    "serverId": "srv_1",
                    "cursor": 2,
                    "hasMore": false,
                    "changes": [
                        [
                            "bookId": bookId, "kind": "note", "id": "n_dirty",
                            "version": 2, "seq": 1, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "remote_overwrite_attempt", "ai": false, "scope": "passage", "extras": [:]],
                        ],
                        [
                            "bookId": bookId, "kind": "note", "id": "n_clean",
                            "version": 2, "seq": 2, "deviceId": "dev-phone", "deleted": false,
                            "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "remote_clean_update", "ai": false, "scope": "passage", "extras": [:]],
                        ],
                    ],
                ])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine.sync()

        let dirtyLocal = try XCTUnwrap(engine.store.record(bookId: bookId, kind: .note, recordId: "n_dirty"))
        XCTAssertTrue(dirtyLocal.dirty, "pull must not clear dirty flag on locally edited record")
        XCTAssertEqual(noteBody(dirtyLocal.payloadJSON), "local_unpushed", "pull must not overwrite dirty local payload")

        let cleanLocal = try XCTUnwrap(engine.store.record(bookId: bookId, kind: .note, recordId: "n_clean"))
        XCTAssertFalse(cleanLocal.dirty)
        XCTAssertEqual(noteBody(cleanLocal.payloadJSON), "remote_clean_update")
    }

    // MARK: 3. Cursor Monotonicity & ServerId Reset Zero-Data-Loss Recovery

    func testCursorMonotonicityAndServerIdResetRecovery() async throws {
        let (engine, transport, dir) = try makePairedEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-cursor"
        var currentServerId = "srv_1"
        var reuploaded: [String] = []

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": currentServerId, "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                let results: [[String: Any]] = changes.enumerated().map { idx, ch in
                    if let rid = ch["id"] as? String { reuploaded.append(rid) }
                    return [
                        "changeId": ch["changeId"] as? String ?? "c\(idx)",
                        "status": "applied",
                        "version": 1,
                        "seq": 2 + idx,
                    ]
                }
                return jsonResponse(200, ["batchId": body["batchId"] as? String ?? "b", "seq": 2 + changes.count, "results": results])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                let sinceParam = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "since" })?.value ?? "0"
                if currentServerId == "srv_1" {
                    if sinceParam == "0" {
                        return jsonResponse(200, [
                            "serverId": "srv_1", "cursor": 5, "hasMore": true,
                            "changes": [[
                                "bookId": bookId, "kind": "note", "id": "n_old",
                                "version": 1, "seq": 5, "deviceId": "dev-phone", "deleted": false,
                                "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "old", "ai": false, "scope": "passage", "extras": [:]],
                            ]],
                        ])
                    }
                    return jsonResponse(200, ["serverId": "srv_1", "cursor": 10, "hasMore": false, "changes": []])
                } else {
                    if sinceParam == "0" {
                        return jsonResponse(200, [
                            "serverId": "srv_2", "cursor": 1, "hasMore": false,
                            "changes": [[
                                "bookId": bookId, "kind": "note", "id": "n_fresh",
                                "version": 1, "seq": 1, "deviceId": "dev-phone", "deleted": false,
                                "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "fresh", "ai": false, "scope": "passage", "extras": [:]],
                            ]],
                        ])
                    }
                    return jsonResponse(200, ["serverId": "srv_2", "cursor": 2, "hasMore": false, "changes": []])
                }
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine.sync()
        XCTAssertEqual(engine.store.serverId, "srv_1")
        XCTAssertEqual(engine.store.cursor, 10)
        XCTAssertNotNil(engine.store.record(bookId: bookId, kind: .note, recordId: "n_old"))

        // Server rotates to srv_2: cursor resets, n_old is preserved & re-queued at baseVersion=0 (zero data loss).
        currentServerId = "srv_2"
        try await engine.sync()
        XCTAssertEqual(engine.store.serverId, "srv_2")
        XCTAssertLessThan(engine.store.cursor, 10)
        XCTAssertNotNil(engine.store.record(bookId: bookId, kind: .note, recordId: "n_fresh"))
        let preserved = try XCTUnwrap(engine.store.record(bookId: bookId, kind: .note, recordId: "n_old"))
        XCTAssertEqual(preserved.serverVersion, 0)
        XCTAssertTrue(preserved.dirty)

        // Follow-up sync re-uploads preserved record cleanly.
        try await engine.sync()
        XCTAssertTrue(reuploaded.contains("n_old"))
    }

    // MARK: 4. Disk Full on Book Blob Never Blocks Record Push or Pull

    func testDiskFullOnBlobNeverBlocksRecordPushOrPull() async throws {
        let (engine, transport, dir) = try makePairedEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookData = Data("large-book-payload".utf8)
        let sha = SHA256.hex(bookData)
        let bookId = "sha256:\(sha)"
        var diskFull = true
        var blobUploaded = false
        var pushedNoteBodies: [String] = []

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/books"), request.httpMethod == "POST" {
                return jsonResponse(200, ["status": "created", "bookId": bookId])
            }
            if path.contains("/v1/blobs/\(sha)"), request.httpMethod == "HEAD" {
                if !blobUploaded {
                    return SyncHTTPResponse(status: 404, headers: ["Upload-Offset": "0"], data: Data())
                }
                return SyncHTTPResponse(status: 200, headers: ["Upload-Offset": "\(bookData.count)", "Upload-Complete": "true"], data: Data())
            }
            if path.contains("/v1/blobs/\(sha)"), request.httpMethod == "PUT" {
                if diskFull {
                    return jsonResponse(507, ["error": ["code": "disk_full", "message": "server disk full"]])
                }
                blobUploaded = true
                return jsonResponse(200, ["ok": true, "sha256": sha])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                let results: [[String: Any]] = changes.enumerated().map { idx, ch in
                    if ch["kind"] as? String == "note", let p = ch["payload"] as? [String: Any], let b = p["body"] as? String {
                        pushedNoteBodies.append(b)
                    }
                    return ["changeId": ch["changeId"] as? String ?? "c\(idx)", "status": "applied", "version": (ch["baseVersion"] as? Int ?? 0) + 1, "seq": idx + 1]
                }
                return jsonResponse(200, ["batchId": body["batchId"] as? String ?? "b", "seq": changes.count, "results": results])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, [
                    "serverId": "srv_1", "cursor": 5, "hasMore": false,
                    "changes": [[
                        "bookId": bookId, "kind": "note", "id": "n_phone",
                        "version": 1, "seq": 5, "deviceId": "dev-phone", "deleted": false,
                        "payload": ["quote": "pq", "prefix": "", "suffix": "", "body": "from phone", "ai": false, "scope": "passage", "extras": [:]],
                    ]],
                ])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        let snapshot = BookSyncSnapshot(
            fileURL: URL(fileURLWithPath: "/tmp/DiskFull.pdf"),
            fileData: bookData,
            format: "pdf",
            title: "DiskFull",
            docId: "doc_df",
            highlights: [HighlightEntry(id: "h_df", color: 2, page: 1, quote: "q", noteID: "h_df")],
            notes: [NoteEntry(id: "h_df", page: 1, quote: "q", body: "note while disk full")],
            words: [],
            locator: .pdf(page: 1)
        )

        try await engine.sync(snapshot: snapshot)
        XCTAssertTrue(engine.store.storageFull)
        XCTAssertEqual(engine.store.waitingBookCount(), 1)
        XCTAssertEqual(engine.status().state, .storageFull)
        XCTAssertFalse(blobUploaded)
        XCTAssertEqual(pushedNoteBodies, ["note while disk full"])
        XCTAssertNotNil(engine.store.record(bookId: bookId, kind: .note, recordId: "n_phone"))

        // Space freed -> next sync uploads blob and clears storageFull.
        diskFull = false
        try await engine.sync(snapshot: snapshot)
        XCTAssertTrue(blobUploaded)
        XCTAssertFalse(engine.store.storageFull)
        XCTAssertEqual(engine.store.waitingBookCount(), 0)
        XCTAssertEqual(engine.status().state, .synced)
    }

    // MARK: 5. Dropped Push Response + Transient 503 Converge Idempotently

    func testDroppedPushResponseAndTransient503ConvergeIdempotently() async throws {
        let (engine, transport, dir) = try makePairedEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-retry"
        enqueueEdit(on: engine, bookId: bookId, recordId: "n_retry", body: "v1")

        var phase = 0 // 0: drop push response, 1: 503, 2+: replay idempotently
        var seenBatchIds: [String] = []

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let batchId = body["batchId"] as? String ?? ""
                let changes = body["changes"] as? [[String: Any]] ?? []
                seenBatchIds.append(batchId)
                phase += 1
                if phase == 1 { throw SyncAPIError.network("connection reset after commit") }
                if phase == 2 { return jsonResponse(503, ["error": ["code": "server_busy", "message": "try again"]]) }
                let results: [[String: Any]] = changes.map { ch in
                    ["changeId": ch["changeId"] as? String ?? "c", "status": "applied", "version": 1, "seq": 1]
                }
                return jsonResponse(200, ["batchId": batchId, "seq": 1, "results": results])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 1, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        // First attempt drops after server accepts -> outbox stays intact.
        do {
            try await engine.sync()
            XCTFail("expected network error on dropped push response")
        } catch let err as SyncAPIError {
            XCTAssertTrue(err.isNetwork)
        }
        XCTAssertEqual(engine.store.outbox().count, 1)

        // Second attempt hits transient 503 -> outbox still intact.
        _ = try? await engine.sync()
        XCTAssertEqual(engine.store.outbox().count, 1)

        // Third attempt succeeds idempotently.
        try await engine.sync()
        XCTAssertTrue(engine.store.outbox().isEmpty)
        XCTAssertEqual(engine.store.record(bookId: bookId, kind: .note, recordId: "n_retry")?.serverVersion, 1)
    }

    // MARK: 6. Conflict Resolution Advances Local serverVersion to Server Head + 1

    func testResolveConflictUpdatesLocalServerVersionToServerHeadPlusOne() async throws {
        let (engine, transport, dir) = try makePairedEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bookId = "book-resolve"
        let noteId = "n_conflict"
        var nextPushBaseVersion: Int?

        let conflict = OpenConflict(
            conflictId: "cf_1",
            bookId: bookId,
            kind: .note,
            recordId: noteId,
            baseVersion: 1,
            baseDeleted: false,
            basePayload: nil,
            sides: [
                ConflictSide(
                    changeId: "c_mac",
                    deviceId: engine.macDeviceId,
                    version: 3,
                    deleted: false,
                    payload: ["quote": .string("q"), "prefix": .string(""), "suffix": .string(""), "body": .string("mac_v3"), "ai": .bool(false), "scope": .string("passage"), "extras": .object([:])],
                    clientTime: "2026-11-28T00:00:01Z"
                ),
                ConflictSide(
                    changeId: "c_phone",
                    deviceId: "dev-phone",
                    version: nil,
                    deleted: false,
                    payload: ["quote": .string("q"), "prefix": .string(""), "suffix": .string(""), "body": .string("phone_v2"), "ai": .bool(false), "scope": .string("passage"), "extras": .object([:])],
                    clientTime: "2026-11-28T00:00:02Z"
                ),
            ],
            openedSeq: 9
        )
        engine.store.saveConflict(conflict, json: conflict.jsonObject().canonicalJSONData())

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/conflicts/cf_1/resolve"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                XCTAssertEqual(body["baseVersion"] as? Int, 3, "resolve must send server head version (3), not conflict.baseVersion (1)")
                return jsonResponse(200, ["status": "applied", "version": 4, "seq": 10])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                nextPushBaseVersion = changes.first?["baseVersion"] as? Int
                let results: [[String: Any]] = changes.map { ch in
                    ["changeId": ch["changeId"] as? String ?? "c", "status": "applied", "version": 5, "seq": 11]
                }
                return jsonResponse(200, ["batchId": body["batchId"] as? String ?? "b", "seq": 11, "results": results])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 11, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine.resolve(conflict: conflict, choice: .combineNotes(body: "merged"))
        let local = try XCTUnwrap(engine.store.record(bookId: bookId, kind: .note, recordId: noteId))
        XCTAssertEqual(local.serverVersion, 4, "resolve must record server head+1 (4), not conflict.baseVersion+1 (2)")

        // Follow-up edit must push with baseVersion == 4.
        enqueueEdit(on: engine, bookId: bookId, recordId: noteId, body: "follow_up")
        try await engine.sync()
        XCTAssertEqual(nextPushBaseVersion, 4)
    }

    // MARK: 7. Remotely Resolved Conflict Clears on Peer Pull

    func testRemotelyResolvedConflictClearsOnPeerPull() async throws {
        let (engine, transport, dir) = try makePairedEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        let conflict = OpenConflict(
            conflictId: "cf_remote",
            bookId: "book-peer",
            kind: .note,
            recordId: "n_peer",
            baseVersion: 1,
            baseDeleted: false,
            basePayload: nil,
            sides: [],
            openedSeq: 2
        )
        engine.store.saveConflict(conflict, json: conflict.jsonObject().canonicalJSONData())
        XCTAssertEqual(engine.conflicts().count, 1)

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["serverId": "srv_1", "ok": true]) }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, [
                    "serverId": "srv_1", "cursor": 3, "hasMore": false,
                    "changes": [[
                        "bookId": "book-peer", "kind": "note", "id": "n_peer",
                        "version": 3, "seq": 3, "deviceId": "dev-mac", "deleted": false,
                        "payload": ["quote": "q", "prefix": "", "suffix": "", "body": "resolved", "ai": false, "scope": "passage", "extras": [:]],
                    ]],
                ])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine.sync()
        XCTAssertTrue(engine.conflicts().isEmpty, "stale local conflict must clear after server reports empty conflicts")
    }

    // MARK: 8. Mid-Pull ServerId Rotation Terminates Without Infinite Loop

    func testServerIdRotationMidPullTerminatesWithoutInfiniteLoop() async throws {
        let (engine, transport, dir) = try makePairedEngine()
        defer { try? FileManager.default.removeItem(at: dir) }

        var pullCalls = 0
        var rotated = false

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/health") {
                return jsonResponse(200, ["serverId": rotated ? "srv_rotated" : "srv_1", "ok": true])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                pullCalls += 1
                if pullCalls == 1 {
                    // Initial sync establishes srv_1.
                    return jsonResponse(200, ["serverId": "srv_1", "cursor": 1, "hasMore": false, "changes": []])
                }
                // Second sync: rotate mid-pull!
                rotated = true
                return jsonResponse(200, ["serverId": "srv_rotated", "cursor": 0, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        try await engine.sync()
        XCTAssertEqual(engine.store.serverId, "srv_1")

        pullCalls = 1 // reset window counter after initial sync
        try await engine.sync()
        XCTAssertEqual(engine.store.serverId, "srv_rotated")
        XCTAssertLessThanOrEqual(pullCalls, 4, "mid-pull serverId rotation must terminate cleanly")
    }
}
