import XCTest
import Foundation
import ReaderCore
import ReaderSync

/// Test-only parser for server-issued `readersync://pair?v=2&...` QR strings.
struct PairingQR: Equatable {
    let version: Int
    let url: URL
    let token: String
    let serverId: String

    static func parse(_ raw: String) throws -> PairingQR {
        guard let comps = URLComponents(string: raw),
              comps.scheme == "readersync",
              comps.host == "pair" else {
            throw SyncAPIError(status: 0, code: .badRequest, message: "invalid pairing QR")
        }
        var params: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            if let value = item.value, params[item.name] == nil { params[item.name] = value }
        }
        guard let v = params["v"].flatMap(Int.init),
              let urlStr = params["url"],
              let url = URL(string: urlStr),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let token = params["token"], !token.isEmpty,
              let serverId = params["server"], !serverId.isEmpty else {
            throw SyncAPIError(status: 0, code: .badRequest, message: "incomplete pairing QR")
        }
        return PairingQR(version: v, url: url, token: token, serverId: serverId)
    }
}

/// Shared integration scenario exercised against both the local HTTP fake server
/// (`FakeServerIntegrationTests`, `READER_SYNC_FAKE_URL`) and the live TailDrive server
/// (`LiveIntegrationTests`, `READER_SYNC_LIVE=1`).
func runSyncServerIntegrationScenario(
    baseURL: URL,
    loopbackLogin: String? = "arturo@local",
    file: StaticString = #filePath,
    line: UInt = #line
) async throws {
    let configuration = SyncClientConfiguration(
        baseURL: baseURL,
        loopbackLogin: loopbackLogin,
        deviceName: "Sync Integration Mac",
        appVersion: "test"
    )
    // Health first so we fail clearly if the target server is down.
    let probe = TailDriveAPI(http: SyncHTTPClient(configuration: configuration, transport: URLSessionSyncTransport()))
    let health = try await probe.health()
    XCTAssertTrue(health.ok, "expected healthy sync server at \(baseURL)", file: file, line: line)

    let macDir = FileManager.default.temporaryDirectory.appendingPathComponent("sync-integ-mac-\(UUID().uuidString)", isDirectory: true)
    let phoneDir = FileManager.default.temporaryDirectory.appendingPathComponent("sync-integ-phone-\(UUID().uuidString)", isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: macDir)
        try? FileManager.default.removeItem(at: phoneDir)
    }

    let macCreds = InMemoryCredentialStore()
    let phoneCreds = InMemoryCredentialStore()
    let mac = try SyncEngine(directory: macDir, configuration: configuration, credentials: macCreds)
    let phone = try SyncEngine(directory: phoneDir, configuration: configuration, credentials: phoneCreds)

    let macPair = try await mac.ensureMacPaired()
    XCTAssertEqual(macPair.kind, .mac, file: file, line: line)
    XCTAssertNotNil(macCreds.load(account: SyncKeychainAccount.credential), file: file, line: line)

    let phoneToken = try await mac.issuePhoneQR()
    let phoneQR = try PairingQR.parse(phoneToken.qr)
    XCTAssertEqual(phoneQR.version, 2, file: file, line: line)
    let phoneRedeem = try await phone.api.redeem(
        token: phoneQR.token,
        deviceId: phone.macDeviceId,
        name: "Sync Integration Phone",
        platform: "android",
        appVersion: "test"
    )
    try phoneCreds.save(account: SyncKeychainAccount.credential, secret: phoneRedeem.credential)
    try phoneCreds.save(account: SyncKeychainAccount.deviceId, secret: phoneRedeem.deviceId)
    try phoneCreds.save(account: SyncKeychainAccount.serverId, secret: phoneRedeem.serverId)
    phone.http.credential = phoneRedeem.credential
    XCTAssertEqual(phoneRedeem.kind, .phone, file: file, line: line)

    let unique = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let fileData = Data("reader-sync-integ-\(unique)".utf8)
    let bookURL = FileManager.default.temporaryDirectory.appendingPathComponent("IntegBook-\(unique).pdf")
    try fileData.write(to: bookURL)
    defer { try? FileManager.default.removeItem(at: bookURL) }

    let highlightId = "h_\(unique)"
    let wordText = "syncword\(unique.prefix(6))"
    let wordId = RecordAdapter.wordId(for: wordText)
    let macSnapshot = BookSyncSnapshot(
        fileURL: bookURL,
        fileData: fileData,
        format: "pdf",
        title: "Integ Book \(unique)",
        docId: "integ-\(unique)",
        highlights: [HighlightEntry(id: highlightId, color: 1, page: 1, quote: "integ quote \(unique)", noteID: highlightId)],
        notes: [NoteEntry(id: highlightId, page: 1, quote: "integ quote \(unique)", body: "mac first note")],
        words: [
            WordEntry(
                id: wordId,
                word: wordText,
                definition: "a test word",
                lookups: [LookupEntry(id: "l_\(unique)", page: 1, quote: wordText, sentence: "a \(wordText) sentence", date: "2026-11-26")]
            ),
        ],
        locator: .pdf(page: 1, point: PDFPoint(x: 1, y: 2))
    )

    try await mac.sync(snapshot: macSnapshot)

    // Deduped upload: HEAD should now be complete, second ingest must not fail.
    try await mac.ingest(macSnapshot)
    let head = try await mac.api.headBlob(sha256: macSnapshot.sha256)
    XCTAssertTrue(head.complete, file: file, line: line)

    try await phone.sync()
    let bookId = mac.store.bookId(forSha256: macSnapshot.sha256)
    XCTAssertNotNil(bookId, file: file, line: line)
    let resolvedBookId = bookId ?? ""
    let phoneNote = phone.store.record(bookId: resolvedBookId, kind: .note, recordId: highlightId)
    XCTAssertNotNil(phoneNote, "phone should pull the Mac note", file: file, line: line)
    let phoneHighlight = phone.store.record(bookId: resolvedBookId, kind: .highlight, recordId: highlightId)
    XCTAssertNotNil(phoneHighlight, file: file, line: line)
    let phoneWord = phone.store.record(bookId: resolvedBookId, kind: .word, recordId: wordId)
    XCTAssertNotNil(phoneWord, file: file, line: line)

    // Both-sides conflict: each device edits the note from the same base.
    let baseVersion = phoneNote?.serverVersion ?? 1
    func editNote(engine: SyncEngine, body: String) {
        let payload = RecordAdapter.notePayload(
            NoteEntry(id: highlightId, page: 1, quote: "integ quote \(unique)", body: body),
            highlightId: highlightId
        )
        let data = payload.canonicalJSONData()
        engine.store.mergeOutbox(
            for: (resolvedBookId, .note, highlightId),
            into: OutboxItem(
                changeId: newChangeId(),
                batchId: newBatchId(),
                bookId: resolvedBookId,
                kind: .note,
                recordId: highlightId,
                baseVersion: baseVersion,
                deleted: false,
                payloadJSON: data,
                clientTime: ISO8601DateFormatter().string(from: Date())
            )
        )
        engine.store.upsertRecord(
            LocalRecordState(
                bookId: resolvedBookId,
                kind: .note,
                recordId: highlightId,
                serverVersion: baseVersion,
                dirty: true,
                deleted: false,
                payloadJSON: data
            )
        )
    }
    editNote(engine: mac, body: "mac conflict body")
    editNote(engine: phone, body: "phone conflict body")
    try await mac.sync()
    try await phone.sync()
    try await mac.sync()
    let open = mac.conflicts() + phone.conflicts()
    XCTAssertFalse(open.isEmpty, "expected a keep-both conflict after both sides edited", file: file, line: line)

    if let conflict = open.first(where: { $0.recordId == highlightId && $0.kind == .note }) {
        try await mac.resolve(conflict: conflict, choice: .combineNotes(body: "mac conflict body\nphone conflict body"))
        try await mac.sync()
        XCTAssertFalse(mac.conflicts().contains(where: { $0.conflictId == conflict.conflictId }), file: file, line: line)
    }

    // Offline edit + reconnect: queue while offline, then push and pull.
    let offlinePayload = RecordAdapter.notePayload(
        NoteEntry(id: highlightId, page: 1, quote: "integ quote \(unique)", body: "offline edit"),
        highlightId: highlightId
    )
    let offlineData = offlinePayload.canonicalJSONData()
    let currentVersion = mac.store.record(bookId: resolvedBookId, kind: .note, recordId: highlightId)?.serverVersion ?? 1
    mac.store.mergeOutbox(
        for: (resolvedBookId, .note, highlightId),
        into: OutboxItem(
            changeId: "c_offline_\(unique)",
            batchId: "b_offline_\(unique)",
            bookId: resolvedBookId,
            kind: .note,
            recordId: highlightId,
            baseVersion: currentVersion,
            deleted: false,
            payloadJSON: offlineData,
            clientTime: ISO8601DateFormatter().string(from: Date())
        )
    )
    mac.store.upsertRecord(
        LocalRecordState(
            bookId: resolvedBookId,
            kind: .note,
            recordId: highlightId,
            serverVersion: currentVersion,
            dirty: true,
            deleted: false,
            payloadJSON: offlineData
        )
    )
    try await mac.sync()
    try await phone.sync()
    let after = phone.store.record(bookId: resolvedBookId, kind: .note, recordId: highlightId)
    var body: String?
    if let data = after?.payloadJSON,
       let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        body = object["body"] as? String
    }
    XCTAssertEqual(body, "offline edit", file: file, line: line)
}
