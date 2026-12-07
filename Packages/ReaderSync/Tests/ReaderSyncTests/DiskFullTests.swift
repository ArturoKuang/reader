import XCTest
import ReaderCore
import ReaderSync

final class DiskFullTests: XCTestCase {
    func testAPIErrorDetectsDiskFull() {
        let body = try! JSONSerialization.data(withJSONObject: ["error": ["code": "disk_full", "message": "free disk is below the floor"]])
        let error = SyncAPIError.parse(status: 507, data: body)
        XCTAssertEqual(error.code, "disk_full")
        XCTAssertEqual(error.status, 507)
        XCTAssertTrue(error.isDiskFull)
        XCTAssertFalse(error.isNetwork)
    }

    func testUpload507EntersStorageFullAndRecordsStillPush() async throws {
        let transport = MockTransport()
        var blobAttempts = 0
        var pushed = false
        transport.handler = { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path.hasSuffix("/v1/health") {
                return jsonResponse(200, ["ok": true, "serverId": "srv_test", "serverVersion": "1.0.0", "protocol": 1, "seq": 0])
            }
            if path.hasSuffix("/v1/pairing/tokens") {
                return jsonResponse(200, [
                    "token": "PAIRTOKEN",
                    "expiresAt": "2099-01-01T00:00:00Z",
                    "qr": "readersync://pair?v=2&url=http://127.0.0.1:8789/v1/reader&token=PAIRTOKEN&server=srv_test",
                ])
            }
            if path.hasSuffix("/v1/pairing/redeem") {
                return jsonResponse(200, ["deviceId": "dev-mac", "credential": "cred-mac", "serverId": "srv_test", "kind": "mac"])
            }
            if path.hasSuffix("/v1/books") && method == "POST" {
                return jsonResponse(200, [
                    "status": "created",
                    "bookId": "sha256:" + "ab" + String(repeating: "0", count: 62),
                    "book": [
                        "bookId": "sha256:" + "ab" + String(repeating: "0", count: 62),
                        "kind": "book",
                        "id": "sha256:" + "ab" + String(repeating: "0", count: 62),
                        "version": 1,
                        "baseVersion": 0,
                        "deleted": false,
                    ],
                ])
            }
            if path.contains("/v1/blobs/") && method == "HEAD" {
                return SyncHTTPResponse(status: 404, headers: ["Upload-Offset": "0"], data: Data())
            }
            if path.contains("/v1/blobs/") && method == "PUT" {
                blobAttempts += 1
                return jsonResponse(507, ["error": ["code": "disk_full", "message": "Mac mini is full"]])
            }
            if path.hasSuffix("/v1/changes") && method == "POST" {
                pushed = true
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                let batchId = body?["batchId"] as? String ?? "batch"
                let changes = body?["changes"] as? [[String: Any]] ?? []
                let results: [[String: Any]] = changes.map { change in
                    [
                        "changeId": change["changeId"] as? String ?? "",
                        "status": "applied",
                        "version": 1,
                        "seq": 1,
                    ]
                }
                return jsonResponse(200, ["batchId": batchId, "seq": 1, "results": results])
            }
            if path.hasSuffix("/v1/changes") && method == "GET" {
                return jsonResponse(200, ["changes": [], "cursor": 1, "hasMore": false, "serverId": "srv_test"])
            }
            if path.hasSuffix("/v1/conflicts") {
                return jsonResponse(200, ["conflicts": []])
            }
            if path.hasSuffix("/v1/devices") {
                return jsonResponse(200, ["devices": []])
            }
            return jsonResponse(404, ["error": ["code": "not_found", "message": path]])
        }

        let (engine, _, _) = try makeEngine(transport: transport)
        let data = Data("hello book".utf8)
        let snapshot = BookSyncSnapshot(
            fileURL: URL(fileURLWithPath: "/tmp/VerifyBook.pdf"),
            fileData: data,
            format: "pdf",
            title: "VerifyBook",
            docId: "doc1",
            highlights: [HighlightEntry(id: "h_1", color: 1, page: 1, quote: "hello", noteID: "h_1")],
            notes: [NoteEntry(id: "h_1", page: 1, quote: "hello", body: "a note")],
            words: [],
            locator: .pdf(page: 1)
        )
        try await engine.sync(snapshot: snapshot)
        XCTAssertGreaterThan(blobAttempts, 0)
        XCTAssertTrue(engine.store.storageFull)
        XCTAssertGreaterThan(engine.store.waitingBookCount(), 0)
        XCTAssertTrue(pushed, "highlights and notes must still push after disk_full")
        XCTAssertEqual(engine.status().state, .storageFull)
        XCTAssertEqual(engine.status().label, "Mac mini is full")
        XCTAssertEqual(engine.status().detail, "Books paused. Highlights and notes still sync.")
        XCTAssertEqual(engine.status().bookBadge, "Waiting for space")
    }

    func testRetryWaitingUploadsReuploadsFromStoredFilePathWhenSpaceClears() async throws {
        let bookBytes = Data("waiting-book-bytes-for-retry".utf8)
        let sha = SHA256.hex(bookBytes)
        let bookId = "sha256:\(sha)"
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("retry-waiting-\(UUID().uuidString).pdf")
        try bookBytes.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        var diskFull = true
        var uploaded = false
        let transport = MockTransport()
        transport.handler = { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["ok": true, "serverId": "srv_retry", "serverVersion": "1.0.0", "protocol": 1, "seq": 0]) }
            if path.hasSuffix("/v1/books") && method == "POST" {
                return jsonResponse(200, ["status": "created", "bookId": bookId])
            }
            if path.contains("/v1/blobs/\(sha)") && method == "HEAD" {
                return uploaded
                    ? SyncHTTPResponse(status: 200, headers: ["Upload-Offset": "\(bookBytes.count)", "Upload-Complete": "true"], data: Data())
                    : SyncHTTPResponse(status: 404, headers: ["Upload-Offset": "0"], data: Data())
            }
            if path.contains("/v1/blobs/\(sha)") && method == "PUT" {
                if diskFull { return jsonResponse(507, ["error": ["code": "disk_full", "message": "full"]]) }
                uploaded = true
                return jsonResponse(200, ["ok": true, "sha256": sha])
            }
            if path.hasSuffix("/v1/changes") && method == "POST" {
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                let changes = body?["changes"] as? [[String: Any]] ?? []
                let results: [[String: Any]] = changes.map { ["changeId": $0["changeId"] as? String ?? "", "status": "applied", "version": 1, "seq": 1] }
                return jsonResponse(200, ["batchId": body?["batchId"] as? String ?? "b", "seq": 1, "results": results])
            }
            if path.hasSuffix("/v1/changes") && method == "GET" { return jsonResponse(200, ["changes": [], "cursor": 1, "hasMore": false, "serverId": "srv_retry"]) }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        let (engine, credentials, dir) = try makeEngine(transport: transport)
        defer { try? FileManager.default.removeItem(at: dir) }
        try credentials.save(account: SyncKeychainAccount.credential, secret: "cred")
        engine.http.credential = "cred"

        let snapshot = BookSyncSnapshot(
            fileURL: tempFile,
            fileData: bookBytes,
            format: "pdf",
            title: "RetryBook",
            docId: "doc_retry",
            highlights: [],
            notes: [],
            words: [],
            locator: .pdf(page: 1)
        )
        try await engine.sync(snapshot: snapshot)
        XCTAssertTrue(engine.store.storageFull)
        XCTAssertEqual(engine.store.waitingBookCount(), 1)
        XCTAssertFalse(uploaded)

        // Free space and invoke retryWaitingUploads() WITHOUT re-passing snapshot.
        diskFull = false
        try await engine.retryWaitingUploads()
        XCTAssertTrue(uploaded, "retryWaitingUploads must upload waiting blob from stored file_path")
        XCTAssertFalse(engine.store.storageFull)
        XCTAssertEqual(engine.store.waitingBookCount(), 0)
    }

    func testRetryWaitingUploadsSkipsFileWhoseBytesChangedOnDisk() async throws {
        let originalBytes = Data("original-book-bytes".utf8)
        let sha = SHA256.hex(originalBytes)
        let bookId = "sha256:\(sha)"
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("retry-mismatch-\(UUID().uuidString).pdf")
        try originalBytes.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        var diskFull = true
        var uploadAttemptsAfterClear = 0
        let transport = MockTransport()
        transport.handler = { request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? ""
            if path.hasSuffix("/v1/health") { return jsonResponse(200, ["ok": true, "serverId": "srv_mismatch", "serverVersion": "1.0.0", "protocol": 1, "seq": 0]) }
            if path.hasSuffix("/v1/books") && method == "POST" {
                return jsonResponse(200, ["status": "created", "bookId": bookId])
            }
            if path.contains("/v1/blobs/\(sha)") && method == "HEAD" {
                return SyncHTTPResponse(status: 404, headers: ["Upload-Offset": "0"], data: Data())
            }
            if path.contains("/v1/blobs/\(sha)") && method == "PUT" {
                if diskFull { return jsonResponse(507, ["error": ["code": "disk_full", "message": "full"]]) }
                uploadAttemptsAfterClear += 1
                return jsonResponse(200, ["ok": true, "sha256": sha])
            }
            if path.hasSuffix("/v1/changes") && method == "POST" {
                let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                let changes = body?["changes"] as? [[String: Any]] ?? []
                let results: [[String: Any]] = changes.map { ["changeId": $0["changeId"] as? String ?? "", "status": "applied", "version": 1, "seq": 1] }
                return jsonResponse(200, ["batchId": body?["batchId"] as? String ?? "b", "seq": 1, "results": results])
            }
            if path.hasSuffix("/v1/changes") && method == "GET" { return jsonResponse(200, ["changes": [], "cursor": 1, "hasMore": false, "serverId": "srv_mismatch"]) }
            if path.hasSuffix("/v1/conflicts") { return jsonResponse(200, ["conflicts": []]) }
            if path.hasSuffix("/v1/devices") { return jsonResponse(200, ["devices": []]) }
            return jsonResponse(200, [:])
        }

        let (engine, credentials, dir) = try makeEngine(transport: transport)
        defer { try? FileManager.default.removeItem(at: dir) }
        try credentials.save(account: SyncKeychainAccount.credential, secret: "cred")
        engine.http.credential = "cred"

        let snapshot = BookSyncSnapshot(
            fileURL: tempFile,
            fileData: originalBytes,
            format: "pdf",
            title: "MismatchBook",
            docId: "doc_mismatch",
            highlights: [],
            notes: [],
            words: [],
            locator: .pdf(page: 1)
        )
        try await engine.sync(snapshot: snapshot)
        XCTAssertEqual(engine.store.waitingBookCount(), 1)

        // Mutate the file on disk so its SHA-256 no longer matches the waiting book record.
        try Data("tampered-different-bytes".utf8).write(to: tempFile)
        diskFull = false
        try await engine.retryWaitingUploads()

        XCTAssertEqual(uploadAttemptsAfterClear, 0, "retryWaitingUploads must never upload bytes whose SHA-256 does not match the recorded book hash")
        XCTAssertEqual(engine.store.waitingBookCount(), 1)
    }
}
