import Foundation
import ReaderCore
import ReaderSync

/// Minimal JSON-lines stdin/stdout driver wrapping the real Mac `SyncEngine` and `SyncStore`
/// for cross-client integration tests (`Scripts/synce2e.sh`).
@main
struct ReaderSyncDriver {
    static func main() async {
        do {
            let options = try DriverOptions.parse(CommandLine.arguments)
            let config = SyncClientConfiguration(
                baseURL: options.baseURL,
                loopbackLogin: options.loopbackLogin,
                deviceName: options.deviceName,
                appVersion: "synce2e"
            )
            let credentials = InMemoryCredentialStore()
            let engine = try SyncEngine(
                directory: options.directory,
                configuration: config,
                credentials: credentials,
                transport: URLSessionSyncTransport()
            )
            writeLine(["ok": .bool(true), "ready": .bool(true), "deviceId": .string(engine.macDeviceId)])

            while let line = readLine(strippingNewline: true) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                let (reply, shouldQuit) = await handleLine(trimmed, engine: engine)
                writeLine(reply)
                if shouldQuit { break }
            }
        } catch {
            writeLine(["ok": .bool(false), "error": .string(String(describing: error))])
            exit(1)
        }
    }

    private static func handleLine(_ line: String, engine: SyncEngine) async -> (JSONObject, Bool) {
        guard let data = line.data(using: .utf8),
              let request = JSONValue.parseObject(data: data),
              let cmd = request.string("cmd") else {
            return (["ok": .bool(false), "error": .string("invalid command JSON")], false)
        }
        do {
            switch cmd {
            case "pair":
                let redeemed = try await engine.ensureMacPaired()
                return ([
                    "ok": .bool(true),
                    "result": .object([
                        "deviceId": .string(redeemed.deviceId),
                        "serverId": .string(redeemed.serverId),
                        "kind": .string(redeemed.kind.rawValue),
                        "isPaired": .bool(engine.isPaired),
                    ]),
                ], false)

            case "issuePhoneQR":
                let issued = try await engine.issuePhoneQR()
                return ([
                    "ok": .bool(true),
                    "result": .object([
                        "token": .string(issued.token),
                        "qr": .string(issued.qr),
                    ]),
                ], false)

            case "devices":
                let list = try await engine.refreshDevices()
                let encoded: [JSONValue] = list.map { device in
                    .object([
                        "deviceId": .string(device.deviceId),
                        "name": .string(device.name),
                        "platform": .string(device.platform),
                        "kind": .string(device.kind.rawValue),
                        "revoked": .bool(device.revoked),
                    ])
                }
                return (["ok": .bool(true), "result": .object(["devices": .array(encoded)])], false)

            case "sync":
                let snapshot = try request.object("snapshot").map(parseSnapshot)
                try await engine.sync(snapshot: snapshot)
                var result: JSONObject = [
                    "status": .object(encodeStatus(engine)),
                    "conflicts": .array(engine.conflicts().map { .object($0.jsonObject()) }),
                    "waitingBooks": .array(encodeWaitingBooks(engine)),
                ]
                if let snapshot, let bookId = engine.store.bookId(forSha256: snapshot.sha256) {
                    result["bookId"] = .string(bookId)
                    result["sha256"] = .string(snapshot.sha256)
                }
                return (["ok": .bool(true), "result": .object(result)], false)

            case "status":
                return (["ok": .bool(true), "result": .object(encodeStatus(engine))], false)

            case "conflicts":
                let items = engine.conflicts().map { JSONValue.object($0.jsonObject()) }
                return (["ok": .bool(true), "result": .object(["conflicts": .array(items)])], false)

            case "resolve":
                guard let conflictId = request.string("conflictId"),
                      let choiceName = request.string("choice") else {
                    return (["ok": .bool(false), "error": .string("resolve requires conflictId and choice")], false)
                }
                guard let conflict = engine.conflicts().first(where: { $0.conflictId == conflictId }) else {
                    return (["ok": .bool(false), "error": .string("unknown conflict \(conflictId)")], false)
                }
                let choice: ConflictChoice
                switch choiceName {
                case "keepSide":
                    choice = .keepSide(request.int("sideIndex") ?? 0)
                case "keepMac":
                    let index = conflict.sides.firstIndex(where: { $0.deviceId == engine.macDeviceId }) ?? 0
                    choice = .keepSide(index)
                case "keepPhone":
                    let index = conflict.sides.firstIndex(where: { $0.deviceId != engine.macDeviceId }) ?? 0
                    choice = .keepSide(index)
                case "combineNotes":
                    choice = .combineNotes(body: request.string("body") ?? "")
                default:
                    return (["ok": .bool(false), "error": .string("unknown choice \(choiceName)")], false)
                }
                try await engine.resolve(conflict: conflict, choice: choice)
                return ([
                    "ok": .bool(true),
                    "result": .object([
                        "status": .object(encodeStatus(engine)),
                        "conflicts": .array(engine.conflicts().map { .object($0.jsonObject()) }),
                    ]),
                ], false)

            case "records":
                guard let bookId = request.string("bookId") else {
                    return (["ok": .bool(false), "error": .string("records requires bookId")], false)
                }
                let rows = engine.store.records(bookId: bookId).map(encodeLocalRecord)
                return (["ok": .bool(true), "result": .object(["records": .array(rows)])], false)

            case "pendingProjections":
                guard let bookId = request.string("bookId") else {
                    return (["ok": .bool(false), "error": .string("pendingProjections requires bookId")], false)
                }
                let rows = engine.takePendingProjectionRecords(forBookIds: [bookId]).map(encodeEnvelope)
                return (["ok": .bool(true), "result": .object(["records": .array(rows)])], false)

            case "headBlob":
                guard let sha256 = request.string("sha256") else {
                    return (["ok": .bool(false), "error": .string("headBlob requires sha256")], false)
                }
                let head = try await engine.api.headBlob(sha256: sha256)
                return ([
                    "ok": .bool(true),
                    "result": .object([
                        "complete": .bool(head.complete),
                        "size": .number(Double(head.size)),
                        "offset": .number(Double(head.offset)),
                    ]),
                ], false)

            case "quit":
                return (["ok": .bool(true)], true)

            default:
                return (["ok": .bool(false), "error": .string("unknown cmd \(cmd)")], false)
            }
        } catch {
            return (["ok": .bool(false), "error": .string(String(describing: error))], false)
        }
    }

    private static func parseSnapshot(_ obj: JSONObject) throws -> BookSyncSnapshot {
        guard let filePath = obj.string("filePath"),
              let format = obj.string("format"),
              let title = obj.string("title") else {
            throw DriverError("snapshot requires filePath, format, title")
        }
        let fileURL = URL(fileURLWithPath: filePath)
        let fileData = try Data(contentsOf: fileURL)
        let highlights: [HighlightEntry] = (obj.array("highlights") ?? []).compactMap { item in
            guard let row = item.object, let id = row.string("id") else { return nil }
            let rects: [[Double]] = (row.array("rects") ?? []).compactMap { rectVal in
                guard let nums = rectVal.array else { return nil }
                let doubles = nums.compactMap(\.double)
                return doubles.count == nums.count ? doubles : nil
            }
            return HighlightEntry(
                id: id,
                color: row.int("color") ?? 1,
                page: row.int("page"),
                cfi: row.string("cfi"),
                quote: row.string("quote") ?? "",
                prefix: row.string("prefix") ?? "",
                suffix: row.string("suffix") ?? "",
                section: row.string("section"),
                rects: rects,
                noteID: row.string("noteId"),
                extras: row.object("extras") ?? [:]
            )
        }
        let notes: [NoteEntry] = (obj.array("notes") ?? []).compactMap { item in
            guard let row = item.object, let id = row.string("id") else { return nil }
            return NoteEntry(
                id: id,
                page: row.int("page"),
                cfi: row.string("cfi"),
                quote: row.string("quote") ?? "",
                prefix: row.string("prefix") ?? "",
                suffix: row.string("suffix") ?? "",
                section: row.string("section"),
                created: row.string("created"),
                updated: row.string("updated"),
                ai: row.bool("ai") ?? false,
                provider: row.string("provider"),
                scope: row.string("scope") ?? "passage",
                body: row.string("body") ?? "",
                extras: row.object("extras") ?? [:]
            )
        }
        let words: [WordEntry] = (obj.array("words") ?? []).compactMap { item in
            guard let row = item.object, let word = row.string("word") else { return nil }
            let id = row.string("id") ?? RecordAdapter.wordId(for: word)
            let lookups: [LookupEntry] = (row.array("lookups") ?? []).compactMap { lookupVal in
                guard let lrow = lookupVal.object, let lid = lrow.string("id") else { return nil }
                return LookupEntry(
                    id: lid,
                    page: lrow.int("page"),
                    cfi: lrow.string("cfi"),
                    section: lrow.string("section"),
                    quote: lrow.string("quote") ?? "",
                    prefix: lrow.string("prefix") ?? "",
                    suffix: lrow.string("suffix") ?? "",
                    sentence: lrow.string("sentence") ?? "",
                    date: lrow.string("date") ?? "",
                    extras: lrow.object("extras") ?? [:]
                )
            }
            return WordEntry(
                id: id,
                word: word,
                definition: row.string("definition") ?? "",
                explanation: row.string("explanation"),
                explanationProvider: row.string("explanationProvider"),
                pronunciation: row.string("pronunciation"),
                partOfSpeech: row.string("partOfSpeech"),
                learned: row.bool("learned") ?? false,
                lookups: lookups,
                extras: row.object("extras") ?? [:]
            )
        }
        let locator: SyncLocator
        if let locObj = obj.object("locator"), let parsed = SyncLocator.parse(from: locObj) {
            locator = parsed
        } else {
            locator = .pdf(page: 1, point: nil)
        }
        return BookSyncSnapshot(
            fileURL: fileURL,
            fileData: fileData,
            format: format,
            title: title,
            docId: obj.string("docId"),
            highlights: highlights,
            notes: notes,
            words: words,
            locator: locator
        )
    }

    private static func encodeStatus(_ engine: SyncEngine) -> JSONObject {
        let status = engine.status()
        var out: JSONObject = [
            "state": .string(status.state.rawValue),
            "conflictCount": .number(Double(status.conflictCount)),
            "waitingBookCount": .number(Double(status.waitingBookCount)),
            "isPaired": .bool(status.isPaired),
            "waitingBooks": .array(encodeWaitingBooks(engine)),
        ]
        if let err = status.lastError {
            out["lastError"] = .string(err)
        }
        return out
    }

    private static func encodeWaitingBooks(_ engine: SyncEngine) -> [JSONValue] {
        engine.waitingBooks().map { item in
            .object([
                "sha256": .string(item.sha256),
                "title": .string(item.title),
                "filename": .string(item.filename),
                "size": .number(Double(item.size)),
            ])
        }
    }

    private static func encodeLocalRecord(_ record: LocalRecordState) -> JSONValue {
        let payloadVal: JSONValue
        if let data = record.payloadJSON, let parsed = JSONValue.parseObject(data: data) {
            payloadVal = .object(parsed)
        } else {
            payloadVal = .null
        }
        return .object([
            "bookId": .string(record.bookId),
            "kind": .string(record.kind.rawValue),
            "id": .string(record.recordId),
            "serverVersion": .number(Double(record.serverVersion)),
            "dirty": .bool(record.dirty),
            "deleted": .bool(record.deleted),
            "payload": payloadVal,
        ])
    }

    private static func encodeEnvelope(_ env: RecordEnvelope) -> JSONValue {
        var obj: JSONObject = [
            "bookId": .string(env.bookId),
            "kind": .string(env.kind.rawValue),
            "id": .string(env.recordId),
            "version": .number(Double(env.version)),
            "baseVersion": .number(Double(env.baseVersion)),
            "deleted": .bool(env.deleted),
            "payload": env.payload.map(JSONValue.object) ?? .null,
        ]
        if let seq = env.seq { obj["seq"] = .number(Double(seq)) }
        if let deviceId = env.deviceId { obj["deviceId"] = .string(deviceId) }
        return .object(obj)
    }

    private static func writeLine(_ object: JSONObject) {
        let data = object.canonicalJSONData()
        if let text = String(data: data, encoding: .utf8) {
            FileHandle.standardOutput.write(Data((text + "\n").utf8))
        }
    }
}

private struct DriverOptions {
    let baseURL: URL
    let directory: URL
    let deviceName: String
    let loopbackLogin: String?

    static func parse(_ args: [String]) throws -> DriverOptions {
        var urlText: String?
        var dirText: String?
        var deviceName = "SyncE2E Mac"
        var loopbackLogin: String? = "synce2e@local"
        var index = 1
        while index < args.count {
            let arg = args[index]
            if arg == "--url", index + 1 < args.count {
                urlText = args[index + 1]
                index += 2
            } else if arg == "--dir", index + 1 < args.count {
                dirText = args[index + 1]
                index += 2
            } else if arg == "--device-name", index + 1 < args.count {
                deviceName = args[index + 1]
                index += 2
            } else if arg == "--loopback-login", index + 1 < args.count {
                loopbackLogin = args[index + 1]
                index += 2
            } else {
                throw DriverError("unknown argument \(arg)")
            }
        }
        guard let urlText, let baseURL = URL(string: urlText) else {
            throw DriverError("missing valid --url")
        }
        guard let dirText else {
            throw DriverError("missing --dir")
        }
        return DriverOptions(
            baseURL: baseURL,
            directory: URL(fileURLWithPath: dirText, isDirectory: true),
            deviceName: deviceName,
            loopbackLogin: loopbackLogin
        )
    }
}

private struct DriverError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}
