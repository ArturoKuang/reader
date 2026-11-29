import XCTest
import ReaderCore
@testable import ReaderSync

final class SyncAuditRegressionTests: XCTestCase {
    func testJSONSupportSortedKeysBooleanSafetyAndNonFiniteSanitization() throws {
        let a = try JSONSupport.data(["b": 1, "a": 2, "c": Double.nan] as [String: Any])
        let b = try JSONSupport.data(["a": 2, "c": Double.infinity, "b": 1] as [String: Any])
        XCTAssertEqual(a, b, "canonical sorted keys must produce identical bytes")

        let obj: [String: Any] = ["flag": NSNumber(value: true), "count": 5, "huge": Double(Int.max)]
        XCTAssertNil(JSONSupport.int(obj, "flag"), "CFBoolean must not be decoded as Int")
        XCTAssertNil(JSONSupport.double(obj, "flag"), "CFBoolean must not be decoded as Double")
        XCTAssertEqual(JSONSupport.bool(obj, "flag"), true)
        XCTAssertEqual(JSONSupport.int(obj, "count"), 5)
        XCTAssertNoThrow(try JSONSupport.data(obj))
    }

    func testPairingQRHandlesDuplicateParamsAndRejectsNonHTTP() throws {
        let valid = "readersync://pair?v=2&v=2&url=https://example.ts.net/v1/reader&token=TOK&server=srv1"
        let parsed = try PairingQR.parse(valid)
        XCTAssertEqual(parsed.serverId, "srv1")

        let evil = "readersync://pair?v=2&url=file:///etc/passwd&token=TOK&server=srv1"
        XCTAssertThrowsError(try PairingQR.parse(evil))
    }

    func testResetForNewServerPreservesLiveLocalRecordsAsDirtyBaseZero() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-sync-reset-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try SyncStore(directory: dir)
        let payload = JSONSupport.data(["body": "Important note"] as JSONObject)
        store.upsertRecord(LocalRecordState(bookId: "b1", kind: .note, recordId: "n1", serverVersion: 4, dirty: false, deleted: false, payloadJSON: payload))
        store.upsertRecord(LocalRecordState(bookId: "b1", kind: .note, recordId: "n_dead", serverVersion: 2, dirty: false, deleted: true, payloadJSON: nil))
        store.rememberBook(sha256: "abc", bookId: "b1", format: "pdf", title: "Book", filename: "b.pdf", docId: nil, size: 100, waitingForSpace: false)
        store.cursor = 42

        store.resetForNewServer()

        XCTAssertEqual(store.cursor, 0)
        XCTAssertNil(store.bookId(forSha256: "abc"))
        XCTAssertNil(store.record(bookId: "b1", kind: .note, recordId: "n_dead"))
        let kept = store.record(bookId: "b1", kind: .note, recordId: "n1")
        XCTAssertEqual(kept?.serverVersion, 0)
        XCTAssertEqual(kept?.dirty, true)
        XCTAssertEqual(store.outbox().map(\.recordId), ["n1"])
        XCTAssertEqual(store.outbox().first?.baseVersion, 0)
    }

    func testSyncPrunesGhostConflictsSkipsHandVocabAndStoresServerResolveVersion() async throws {
        let transport = MockTransport()
        var pushedRecordIds: [String] = []
        var serverConflicts: [[String: Any]] = [
            [
                "conflictId": "cf_live",
                "bookId": "book-1",
                "kind": "note",
                "id": "n_conf",
                "baseVersion": 2,
                "openedSeq": 9,
                "base": ["deleted": false, "payload": ["body": "old"]],
                "sides": [
                    ["changeId": "c1", "deviceId": "dev-mac", "version": 5, "deleted": false, "payload": ["body": "Mac edit", "quote": "q", "prefix": "", "suffix": "", "ai": false, "scope": "passage", "extras": [:]]],
                    ["changeId": "c2", "deviceId": "dev-phone", "deleted": false, "payload": ["body": "Phone edit", "quote": "q", "prefix": "", "suffix": "", "ai": false, "scope": "passage", "extras": [:]]],
                ],
            ]
        ]

        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/books") {
                return jsonResponse(200, ["bookId": "book-1"])
            }
            if path.contains("/v1/blobs/"), request.httpMethod == "HEAD" {
                return SyncHTTPResponse(status: 200, headers: ["Content-Length": "10"], data: Data())
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "POST" {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let changes = body["changes"] as? [[String: Any]] ?? []
                for c in changes {
                    if let id = c["id"] as? String { pushedRecordIds.append(id) }
                }
                let results: [[String: Any]] = changes.map { c in
                    ["changeId": c["changeId"] as? String ?? "", "status": "applied", "version": (c["baseVersion"] as? Int ?? 0) + 1]
                }
                return jsonResponse(200, ["results": results])
            }
            if path.hasSuffix("/v1/health") {
                return jsonResponse(200, ["serverId": "srv_1", "ok": true])
            }
            if path.hasSuffix("/v1/changes"), request.httpMethod == "GET" {
                return jsonResponse(200, ["serverId": "srv_1", "cursor": 10, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/conflicts"), request.httpMethod == "GET" {
                return jsonResponse(200, ["conflicts": serverConflicts])
            }
            if path.contains("/v1/conflicts/cf_live/resolve"), request.httpMethod == "POST" {
                serverConflicts = []
                return jsonResponse(200, ["version": 6, "seq": 11])
            }
            if path.hasSuffix("/v1/devices") {
                return jsonResponse(200, ["devices": []])
            }
            return jsonResponse(404, [:])
        }

        let (engine, credentials, _) = try makeEngine(transport: transport)
        try credentials.save(account: SyncKeychainAccount.credential, secret: "cred")
        engine.http.credential = "cred"

        let handWord = WordEntry(id: "hand_1", word: "bespoke", definition: "custom")
        let syncedWord = WordEntry(id: "w_lucid", word: "lucid", definition: "clear")
        let snap = BookSyncSnapshot(
            fileURL: URL(fileURLWithPath: "/tmp/book.pdf"),
            fileData: Data("pdf-bytes".utf8),
            format: "pdf",
            title: "Book",
            docId: nil,
            highlights: [],
            notes: [],
            words: [handWord, syncedWord],
            locator: .pdf(page: 1)
        )
        try await engine.sync(snapshot: snap)

        XCTAssertFalse(pushedRecordIds.contains("hand_1"), "hand_ vocabulary must not sync (SYNC_SPEC D12)")
        XCTAssertTrue(pushedRecordIds.contains("w_lucid"))
        XCTAssertEqual(engine.conflicts().count, 1)
        XCTAssertEqual(engine.conflicts().first?.openedSeq, 9)
        XCTAssertEqual(engine.conflicts().first?.basePayload?.string("body"), "old")

        // Resolve conflict and verify server-returned version (6, not baseVersion+1 = 3) is stored.
        let conflict = try XCTUnwrap(engine.conflicts().first)
        try await engine.resolve(conflict: conflict, choice: .keepSide(0))
        XCTAssertTrue(engine.conflicts().isEmpty)
        XCTAssertEqual(engine.store.record(bookId: "book-1", kind: .note, recordId: "n_conf")?.serverVersion, 6)

        // Ghost conflict pruning: seed a stale conflict locally and ensure sync prunes it.
        let ghost = OpenConflict(conflictId: "cf_ghost", bookId: "book-1", kind: .note, recordId: "n_x", baseVersion: 1, baseDeleted: nil, basePayload: nil, sides: [], openedSeq: nil)
        engine.store.saveConflict(ghost, json: JSONSupport.data(ghost.jsonObject()))
        XCTAssertEqual(engine.conflicts().count, 1)
        try await engine.sync()
        XCTAssertTrue(engine.conflicts().isEmpty)
    }

    func testOpenWireTypesRejectUnknownConflictKindAndPreserveFutureVariants() {
        XCTAssertNil(OpenConflict.parse(["conflictId": "cf_x", "kind": "future_kind", "bookId": "b1", "id": "r1"]))
        XCTAssertEqual(DeviceKind(rawValue: "ipad"), .other("ipad"))
        XCTAssertEqual(DeviceKind.other("ipad").rawValue, "ipad")
        XCTAssertEqual(SyncErrorCode(rawValue: "rate_limited"), .other("rate_limited"))

        let unknownOutcome = ChangeResult.parse(["changeId": "c1", "status": "queued_async"])
        XCTAssertEqual(unknownOutcome?.outcome, .unknown(status: "queued_async"))

        let futureLocator = SyncLocator.parse(from: ["format": "cbz", "frame": 7])
        XCTAssertEqual(futureLocator, .other(format: "cbz", raw: ["format": "cbz", "frame": 7]))
    }

    func testCombineNotesRejectsWordKind() {
        let wordConflict = OpenConflict(
            conflictId: "cf_w",
            bookId: "b1",
            kind: .word,
            recordId: "w_test",
            baseVersion: 1,
            baseDeleted: false,
            basePayload: nil,
            sides: [ConflictSide(changeId: "c1", deviceId: "mac", version: 2, deleted: false, payload: ["word": "test"], clientTime: nil)],
            openedSeq: nil
        )
        XCTAssertThrowsError(try ConflictResolution.prepare(conflict: wordConflict, choice: .combineNotes(body: "x"), macDeviceIds: ["mac"]))
    }

    func testDownloadBlobDetectsChecksumMismatch() async throws {
        let transport = MockTransport()
        let good = Data("hello world".utf8)
        let goodSha = SHA256.hex(good)
        transport.handler = { _ in
            SyncHTTPResponse(status: 200, headers: [:], data: Data("corrupted!".utf8))
        }
        let client = SyncHTTPClient(configuration: SyncClientConfiguration(baseURL: SyncClientConfiguration.loopbackTestURL), credential: "c", transport: transport)
        let api = TailDriveAPI(http: client)
        do {
            _ = try await api.downloadBlob(sha256: goodSha)
            XCTFail("expected checksum mismatch error")
        } catch let error as SyncAPIError {
            XCTAssertEqual(error.code, "corrupt_download")
        }
    }
}
