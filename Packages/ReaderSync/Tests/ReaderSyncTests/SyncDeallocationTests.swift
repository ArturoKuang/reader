import Darwin
import Foundation
import ReaderCore
import XCTest
@testable import ReaderSync

/// C9.1 Deallocation tests for `ReaderSync` (spec §7.9.1):
/// Verifies via weak references that `SyncStore` and `SyncEngine` deallocate cleanly after real
/// work, AND proves at the OS file-descriptor level that the SQLite handle is closed on `deinit`.
final class SyncDeallocationTests: XCTestCase {
    private func openFilePaths(matchingPathPrefix prefix: String) -> [String] {
        let canonicalPrefix = URL(fileURLWithPath: prefix).standardizedFileURL.resolvingSymlinksInPath().path
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd") else {
            return []
        }
        var matches: [String] = []
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        for name in names {
            guard let fd = Int32(name), fd >= 0 else { continue }
            if fcntl(fd, F_GETPATH, &buffer) == 0 {
                let path = String(cString: buffer)
                let canonical = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
                if canonical.hasPrefix(canonicalPrefix) {
                    matches.append(canonical)
                }
            }
        }
        return matches
    }

    func testSyncStoreDeallocatesAndClosesSQLiteHandle() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader-sync-dealloc-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sqlitePrefix = dir.appendingPathComponent("sync.sqlite").path
        XCTAssertTrue(
            openFilePaths(matchingPathPrefix: sqlitePrefix).isEmpty,
            "No sync.sqlite FD should exist before creating SyncStore"
        )

        weak var weakStore: SyncStore?
        var openWhileAlive: [String] = []

        try autoreleasepool {
            let store = try SyncStore(directory: dir)
            weakStore = store
            store.setMeta("device_id", "dev-dealloc-1")
            let payload = Data("{\"quote\":\"dealloc check\",\"color\":1}".utf8)
            store.upsertRecord(LocalRecordState(
                bookId: "b-1",
                kind: .highlight,
                recordId: "h-1",
                serverVersion: 0,
                dirty: true,
                deleted: false,
                payloadJSON: payload
            ))
            XCTAssertEqual(store.meta("device_id"), "dev-dealloc-1")
            openWhileAlive = openFilePaths(matchingPathPrefix: sqlitePrefix)
        }

        XCTAssertFalse(
            openWhileAlive.isEmpty,
            "Expected at least one open FD for sync.sqlite while SyncStore was alive"
        )
        XCTAssertNil(weakStore, "SyncStore must deallocate when no strong references remain")

        let openAfterDeinit = openFilePaths(matchingPathPrefix: sqlitePrefix)
        XCTAssertTrue(
            openAfterDeinit.isEmpty,
            "SyncStore.deinit must close the SQLite handle; still open: \(openAfterDeinit)"
        )
    }

    func testSyncEngineDeallocatesAndClosesSQLiteHandleAfterSyncActivity() async throws {
        let transport = MockTransport()
        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/v1/pairing/tokens") {
                return jsonResponse(200, [
                    "token": "MACTOKEN",
                    "expiresAt": "2099-01-01T00:00:00Z",
                    "qr": "readersync://pair?v=2&url=http://127.0.0.1:8789/v1/reader&token=MACTOKEN&server=srv_test",
                ])
            }
            if path.hasSuffix("/v1/pairing/redeem") {
                return jsonResponse(200, [
                    "deviceId": "dev-mac-dealloc",
                    "credential": "secret-cred",
                    "serverId": "srv_test",
                    "kind": "mac",
                ])
            }
            if path.hasSuffix("/v1/health") {
                return jsonResponse(200, [
                    "ok": true,
                    "serverId": "srv_test",
                    "apiVersion": "3.2",
                    "storage": [
                        "freeBytes": 1_000_000_000,
                        "totalBytes": 2_000_000_000,
                        "full": false,
                    ],
                ])
            }
            if path.hasSuffix("/v1/changes") {
                return jsonResponse(200, ["nextSeq": 1, "hasMore": false, "changes": []])
            }
            if path.hasSuffix("/v1/conflicts") {
                return jsonResponse(200, ["conflicts": []])
            }
            if path.hasSuffix("/v1/devices") {
                return jsonResponse(200, ["devices": []])
            }
            return jsonResponse(404, [:])
        }

        var dirURL: URL?
        defer { if let dirURL { try? FileManager.default.removeItem(at: dirURL) } }

        weak var weakEngine: SyncEngine?
        weak var weakStore: SyncStore?
        var sqlitePrefix = ""

        try await {
            let (engine, _, dir) = try makeEngine(transport: transport)
            dirURL = dir
            sqlitePrefix = dir.appendingPathComponent("sync.sqlite").path
            weakEngine = engine
            weakStore = engine.store

            _ = try await engine.ensureMacPaired()
            try await engine.sync()

            // Verify SQLite is genuinely open during engine lifetime.
            XCTAssertFalse(
                openFilePaths(matchingPathPrefix: sqlitePrefix).isEmpty,
                "Expected sync.sqlite FD to be open while SyncEngine holds SyncStore"
            )
        }()

        await Task.yield()

        XCTAssertNil(weakEngine, "SyncEngine must deallocate once dropped")
        XCTAssertNil(weakStore, "SyncStore owned by SyncEngine must deallocate once SyncEngine is dropped")

        let openAfter = openFilePaths(matchingPathPrefix: sqlitePrefix)
        XCTAssertTrue(
            openAfter.isEmpty,
            "SQLite handle must be closed after SyncEngine + SyncStore deinit; still open: \(openAfter)"
        )
    }
}
