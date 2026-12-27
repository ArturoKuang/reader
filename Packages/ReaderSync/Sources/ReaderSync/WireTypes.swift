import Foundation
import ReaderCore

/// Extensible paired device kind. Known roles are typed; future clients (e.g. "ipad", "web")
/// round-trip safely through `.other(String)`.
public enum DeviceKind: RawRepresentable, Equatable, Hashable, Sendable, ExpressibleByStringLiteral {
    case mac
    case phone
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "mac": self = .mac
        case "phone": self = .phone
        default: self = .other(rawValue)
        }
    }

    public init(stringLiteral value: String) {
        self.init(rawValue: value)
    }

    public var rawValue: String {
        switch self {
        case .mac: return "mac"
        case .phone: return "phone"
        case .other(let raw): return raw
        }
    }
}

/// Extensible reading position locator. Eliminates impossible mixed PDF+EPUB states
/// while preserving unknown future formats via `.other(format:raw:)`.
public enum SyncLocator: Equatable, Sendable {
    case pdf(page: Int, point: PDFPoint? = nil)
    case epub(cfi: String, progression: Double? = nil)
    case markdown(anchor: String, progression: Double? = nil)
    case other(format: String, raw: JSONObject)

    public var format: String {
        switch self {
        case .pdf: return "pdf"
        case .epub: return "epub"
        case .markdown: return "markdown"
        case .other(let format, _): return format
        }
    }

    public func jsonObject() -> JSONObject {
        switch self {
        case .pdf(let page, let point):
            var object: JSONObject = [
                "format": .string("pdf"),
                "page": .number(Double(max(page, 1))),
            ]
            if let point {
                object["point"] = .object([
                    "x": .number(point.x),
                    "y": .number(point.y),
                ])
            }
            return object
        case .epub(let cfi, let progression):
            var object: JSONObject = [
                "format": .string("epub"),
                "cfi": .string(cfi),
            ]
            if let progression {
                object["progression"] = .number(progression)
            }
            return object
        case .markdown(let anchor, let progression):
            var object: JSONObject = [
                "format": .string("markdown"),
                "anchor": .string(anchor),
            ]
            if let progression {
                object["progression"] = .number(progression)
            }
            return object
        case .other(let format, var raw):
            raw["format"] = .string(format)
            return raw
        }
    }

    public static func parse(from object: JSONObject) -> SyncLocator? {
        guard let format = object.string("format"), !format.isEmpty else { return nil }
        switch format {
        case "pdf":
            guard let page = object.int("page") else { return nil }
            let point: PDFPoint?
            if let p = object.object("point"), let x = p.double("x"), let y = p.double("y") {
                point = PDFPoint(x: x, y: y)
            } else {
                point = nil
            }
            return .pdf(page: page, point: point)
        case "epub":
            guard let cfi = object.string("cfi") else { return nil }
            return .epub(cfi: cfi, progression: object.double("progression"))
        case "markdown":
            guard let anchor = object.string("anchor"), !anchor.isEmpty else { return nil }
            return .markdown(anchor: anchor, progression: object.double("progression"))
        default:
            return .other(format: format, raw: object)
        }
    }

    public static func parse(fromPositionPayload payload: JSONObject) -> SyncLocator? {
        guard let locator = payload.object("locator") else { return nil }
        return parse(from: locator)
    }
}

/// What a position says besides its locator, for the library of another device. Kept in `extras`.
public struct PlaceRead: Equatable, Sendable {
    /// When the reader was here.
    public var read: String
    /// The sentence at the top of the page, and the chapter it is in.
    public var line: String?
    public var section: String?
    /// What comes just before the line, when its chapter has the same line more than once.
    public var before: String?
    /// How far through the book, from 0 to 1.
    public var fraction: Double?

    public init(read: String, line: String?, section: String?, before: String? = nil, fraction: Double? = nil) {
        self.read = read
        self.line = line
        self.section = section
        self.before = before
        self.fraction = fraction
    }

    /// Nil for a position from a version of Reader that did not say when it was read.
    init?(extras: JSONObject?) {
        guard let extras, let read = extras.string("read"), let date = parseDate(read) else { return nil }
        self.init(read: ISO8601Clock.string(from: date), line: extras.string("line"), section: extras.string("section"),
                  before: extras.string("before"), fraction: extras.double("fraction"))
    }

    var extras: JSONObject {
        var object: JSONObject = ["read": .string(read)]
        if let line, !line.isEmpty { object["line"] = .string(String(line.prefix(300))) }
        if let section, !section.isEmpty { object["section"] = .string(section) }
        if let before, !before.isEmpty { object["before"] = .string(before) }
        if let fraction { object["fraction"] = .number((min(max(fraction, 0), 1) * 10_000).rounded() / 10_000) }
        return object
    }

    func isSamePlace(as other: PlaceRead) -> Bool { extras["line"] == other.extras["line"] && section == other.section }
}

public struct HealthResponse: Equatable, Sendable {
    public var ok: Bool
    public var serverId: String
    public var serverVersion: String
    public var protocolVersion: Int
    public var seq: Int

    public init(ok: Bool, serverId: String, serverVersion: String, protocolVersion: Int, seq: Int) {
        self.ok = ok
        self.serverId = serverId
        self.serverVersion = serverVersion
        self.protocolVersion = protocolVersion
        self.seq = seq
    }

    public static func parse(_ data: Data) throws -> HealthResponse {
        let object = try JSONSupport.jsonObject(from: data)
        return HealthResponse(
            ok: object.bool("ok") ?? false,
            serverId: object.string("serverId") ?? "",
            serverVersion: object.string("serverVersion") ?? "",
            protocolVersion: object.int("protocol") ?? 0,
            seq: object.int("seq") ?? 0
        )
    }
}

public struct IssuedPairingToken: Equatable, Sendable {
    public var token: String
    public var expiresAt: Date
    public var qr: String

    public static func parse(_ data: Data) throws -> IssuedPairingToken {
        let object = try JSONSupport.jsonObject(from: data)
        guard let token = object.string("token"), let qr = object.string("qr") else {
            throw SyncAPIError(status: 0, code: .badRequest, message: "pairing token response is missing fields")
        }
        return IssuedPairingToken(token: token, expiresAt: parseDate(object.string("expiresAt")) ?? Date().addingTimeInterval(600), qr: qr)
    }
}

public struct RedeemResponse: Equatable, Sendable {
    public var deviceId: String
    public var credential: String
    public var serverId: String
    public var kind: DeviceKind

    public init(deviceId: String, credential: String, serverId: String, kind: DeviceKind) {
        self.deviceId = deviceId
        self.credential = credential
        self.serverId = serverId
        self.kind = kind
    }

    public static func parse(_ data: Data) throws -> RedeemResponse {
        let object = try JSONSupport.jsonObject(from: data)
        guard let deviceId = object.string("deviceId"),
              let credential = object.string("credential"),
              let serverId = object.string("serverId"),
              let kind = object.string("kind") else {
            throw SyncAPIError(status: 0, code: .badRequest, message: "redeem response is missing fields")
        }
        return RedeemResponse(deviceId: deviceId, credential: credential, serverId: serverId, kind: DeviceKind(rawValue: kind))
    }
}

public struct PairedDevice: Equatable, Sendable, Identifiable {
    public var deviceId: String
    public var name: String
    public var platform: String
    public var kind: DeviceKind
    public var createdAt: Date?
    public var lastSeenAt: Date?
    public var revoked: Bool

    public var id: String { deviceId }
    public var isPhone: Bool { kind == .phone }
    public var isMac: Bool { kind == .mac }

    public init(
        deviceId: String,
        name: String,
        platform: String,
        kind: DeviceKind,
        createdAt: Date?,
        lastSeenAt: Date?,
        revoked: Bool
    ) {
        self.deviceId = deviceId
        self.name = name
        self.platform = platform
        self.kind = kind
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
        self.revoked = revoked
    }

    public static func parseList(_ data: Data) throws -> [PairedDevice] {
        let object = try JSONSupport.jsonObject(from: data)
        let items = object.array("devices") ?? []
        return items.compactMap { item in
            guard let row = item.object, let deviceId = row.string("deviceId") else { return nil }
            return PairedDevice(
                deviceId: deviceId,
                name: row.string("name") ?? deviceId,
                platform: row.string("platform") ?? "",
                kind: DeviceKind(rawValue: row.string("kind") ?? ""),
                createdAt: parseDate(row.string("createdAt")),
                lastSeenAt: parseDate(row.string("lastSeenAt")),
                revoked: row.bool("revoked") ?? false
            )
        }
    }
}

public struct PushChange: Equatable, Sendable {
    public var changeId: String
    public var bookId: String
    public var kind: RecordKind
    public var recordId: String
    public var baseVersion: Int
    public var deleted: Bool
    public var clientTime: String?
    public var payload: JSONObject?

    public init(changeId: String, bookId: String, kind: RecordKind, recordId: String, baseVersion: Int, deleted: Bool, clientTime: String?, payload: JSONObject?) {
        self.changeId = changeId
        self.bookId = bookId
        self.kind = kind
        self.recordId = recordId
        self.baseVersion = baseVersion
        self.deleted = deleted
        self.clientTime = clientTime
        self.payload = payload
    }

    public func jsonObject() -> JSONObject {
        var object: JSONObject = [
            "changeId": .string(changeId),
            "bookId": .string(bookId),
            "kind": .string(kind.rawValue),
            "id": .string(recordId),
            "baseVersion": .number(Double(baseVersion)),
            "deleted": .bool(deleted),
            "payload": payload.map(JSONValue.object) ?? .null,
        ]
        if let clientTime { object["clientTime"] = .string(clientTime) }
        return object
    }
}

/// Discriminated per-change outcome from `POST /v1/changes`.
/// Illegal combinations (e.g. `applied` with an error code) are unrepresentable;
/// `.unknown(status:)` keeps clients forward-compatible with future server statuses.
public enum ChangeOutcome: Equatable, Sendable {
    case applied(version: Int, seq: Int?)
    case noop(version: Int?, seq: Int?)
    case conflict(conflictId: String?, version: Int?)
    case rejected(code: SyncErrorCode, message: String)
    case unknown(status: String)
}

public struct ChangeResult: Equatable, Sendable {
    public var changeId: String
    public var outcome: ChangeOutcome

    public init(changeId: String, outcome: ChangeOutcome) {
        self.changeId = changeId
        self.outcome = outcome
    }

    public var status: String {
        switch outcome {
        case .applied: return "applied"
        case .noop: return "noop"
        case .conflict: return "conflict"
        case .rejected: return "rejected"
        case .unknown(let raw): return raw
        }
    }

    public var version: Int? {
        switch outcome {
        case .applied(let v, _): return v
        case .noop(let v, _): return v
        case .conflict(_, let v): return v
        case .rejected, .unknown: return nil
        }
    }

    public var seq: Int? {
        switch outcome {
        case .applied(_, let s), .noop(_, let s): return s
        case .conflict, .rejected, .unknown: return nil
        }
    }

    public var conflictId: String? {
        if case .conflict(let id, _) = outcome { return id }
        return nil
    }

    public var errorCode: String? {
        if case .rejected(let code, _) = outcome { return code.rawValue }
        return nil
    }

    public var errorMessage: String? {
        if case .rejected(_, let message) = outcome { return message }
        return nil
    }

    public var isApplied: Bool {
        switch outcome {
        case .applied, .noop: return true
        case .conflict, .rejected, .unknown: return false
        }
    }

    public var isConflict: Bool {
        if case .conflict = outcome { return true }
        return false
    }

    public static func parse(_ object: JSONObject) -> ChangeResult? {
        guard let changeId = object.string("changeId"), let status = object.string("status") else { return nil }
        let outcome: ChangeOutcome
        switch status {
        case "applied":
            guard let version = object.int("version") else { return nil }
            outcome = .applied(version: version, seq: object.int("seq"))
        case "noop":
            outcome = .noop(version: object.int("version"), seq: object.int("seq"))
        case "conflict":
            outcome = .conflict(conflictId: object.string("conflictId"), version: object.int("version"))
        case "rejected":
            let error = object.object("error")
            let code = SyncErrorCode(rawValue: error?.string("code") ?? "bad_request")
            let message = error?.string("message") ?? code.rawValue
            outcome = .rejected(code: code, message: message)
        default:
            outcome = .unknown(status: status)
        }
        return ChangeResult(changeId: changeId, outcome: outcome)
    }
}

public struct PushResponse: Equatable, Sendable {
    public var batchId: String
    public var seq: Int
    public var results: [ChangeResult]

    public static func parse(_ data: Data) throws -> PushResponse {
        let object = try JSONSupport.jsonObject(from: data)
        let results = (object.array("results") ?? []).compactMap { $0.object.flatMap(ChangeResult.parse) }
        return PushResponse(batchId: object.string("batchId") ?? "", seq: object.int("seq") ?? 0, results: results)
    }
}

public struct ConflictSide: Equatable, Sendable {
    public var changeId: String
    public var deviceId: String
    public var version: Int?
    public var deleted: Bool
    public var payload: JSONObject?
    public var clientTime: String?

    public init(changeId: String, deviceId: String, version: Int?, deleted: Bool, payload: JSONObject?, clientTime: String?) {
        self.changeId = changeId
        self.deviceId = deviceId
        self.version = version
        self.deleted = deleted
        self.payload = payload
        self.clientTime = clientTime
    }

    public func jsonObject() -> JSONObject {
        var object: JSONObject = [
            "changeId": .string(changeId),
            "deviceId": .string(deviceId),
            "deleted": .bool(deleted),
        ]
        if let version { object["version"] = .number(Double(version)) }
        if let clientTime { object["clientTime"] = .string(clientTime) }
        if let payload { object["payload"] = .object(payload) }
        return object
    }

    public static func parse(_ object: JSONObject) -> ConflictSide {
        ConflictSide(
            changeId: object.string("changeId") ?? "",
            deviceId: object.string("deviceId") ?? "",
            version: object.int("version"),
            deleted: object.bool("deleted") ?? false,
            payload: object.object("payload"),
            clientTime: object.string("clientTime")
        )
    }
}

public struct OpenConflict: Equatable, Sendable, Identifiable {
    public var conflictId: String
    public var bookId: String
    public var kind: RecordKind
    public var recordId: String
    public var baseVersion: Int
    public var baseDeleted: Bool?
    public var basePayload: JSONObject?
    public var sides: [ConflictSide]
    public var openedSeq: Int?

    public var id: String { conflictId }

    public init(
        conflictId: String,
        bookId: String,
        kind: RecordKind,
        recordId: String,
        baseVersion: Int,
        baseDeleted: Bool?,
        basePayload: JSONObject?,
        sides: [ConflictSide],
        openedSeq: Int?
    ) {
        self.conflictId = conflictId
        self.bookId = bookId
        self.kind = kind
        self.recordId = recordId
        self.baseVersion = baseVersion
        self.baseDeleted = baseDeleted
        self.basePayload = basePayload
        self.sides = sides
        self.openedSeq = openedSeq
    }

    public func jsonObject() -> JSONObject {
        var object: JSONObject = [
            "conflictId": .string(conflictId),
            "bookId": .string(bookId),
            "kind": .string(kind.rawValue),
            "id": .string(recordId),
            "baseVersion": .number(Double(baseVersion)),
            "sides": .array(sides.map { .object($0.jsonObject()) }),
        ]
        if let openedSeq {
            object["openedSeq"] = .number(Double(openedSeq))
        }
        if baseDeleted != nil || basePayload != nil {
            var base: JSONObject = [:]
            if let baseDeleted { base["deleted"] = .bool(baseDeleted) }
            if let basePayload { base["payload"] = .object(basePayload) }
            object["base"] = .object(base)
        }
        return object
    }

    public static func parse(_ object: JSONObject) -> OpenConflict? {
        guard let conflictId = object.string("conflictId"),
              let rawKind = object.string("kind"),
              let kind = RecordKind(rawValue: rawKind) else {
            return nil
        }
        let base = object.object("base")
        return OpenConflict(
            conflictId: conflictId,
            bookId: object.string("bookId") ?? "",
            kind: kind,
            recordId: object.string("id") ?? "",
            baseVersion: object.int("baseVersion") ?? 0,
            baseDeleted: base?.bool("deleted"),
            basePayload: base?.object("payload"),
            sides: (object.array("sides") ?? []).compactMap { $0.object.map(ConflictSide.parse) },
            openedSeq: object.int("openedSeq")
        )
    }
}

public struct RecordEnvelope: Equatable, Sendable {
    public var bookId: String
    public var kind: RecordKind
    public var recordId: String
    public var version: Int
    public var baseVersion: Int
    public var deleted: Bool
    public var deviceId: String?
    public var changeId: String?
    public var clientTime: String?
    public var seq: Int?
    public var payload: JSONObject?
    public var conflict: OpenConflict?

    public init(
        bookId: String,
        kind: RecordKind,
        recordId: String,
        version: Int,
        baseVersion: Int,
        deleted: Bool,
        deviceId: String?,
        changeId: String?,
        clientTime: String?,
        seq: Int?,
        payload: JSONObject?,
        conflict: OpenConflict?
    ) {
        self.bookId = bookId
        self.kind = kind
        self.recordId = recordId
        self.version = version
        self.baseVersion = baseVersion
        self.deleted = deleted
        self.deviceId = deviceId
        self.changeId = changeId
        self.clientTime = clientTime
        self.seq = seq
        self.payload = payload
        self.conflict = conflict
    }

    /// Typed reading position locator when this envelope is a non-deleted `.position` record.
    public var positionLocator: SyncLocator? {
        guard kind == .position, !deleted, let payload else { return nil }
        return SyncLocator.parse(fromPositionPayload: payload)
    }

    /// When and where in the text this position was read, if its device said.
    public var placeRead: PlaceRead? {
        guard kind == .position, !deleted else { return nil }
        return PlaceRead(extras: payload?.object("extras"))
    }

    /// The place this position names, as the reading views take it.
    public var readingPosition: ReadingPosition? {
        let place = placeRead
        switch positionLocator {
        case .pdf(let page, _): return ReadingPosition(page: page, quote: place?.line, readsOn: true)
        case .epub(let cfi, _):
            return EPUBCFI(value: cfi)?.spineIndex.map { ReadingPosition(page: $0 + 1, cfi: cfi, quote: place?.line, prefix: place?.before, readsOn: true) }
        case .markdown(let anchor, _):
            return MarkdownAnchor(value: anchor).map { ReadingPosition(page: $0.sectionIndex + 1, cfi: anchor, quote: place?.line, prefix: place?.before, readsOn: true) }
        case .other, nil: return nil
        }
    }

    /// The position to go on from. The server's order decides, but a device that was offline sends its
    /// place late, so the time it was read decides once it is known.
    public static func newestPosition(_ positions: [RecordEnvelope]) -> RecordEnvelope? {
        guard let last = positions.max(by: { ($0.seq ?? 0) < ($1.seq ?? 0) }) else { return nil }
        guard last.placeRead != nil else { return last }
        return positions.filter { $0.placeRead != nil }.max { ($0.placeRead?.read ?? "", $0.seq ?? 0) < ($1.placeRead?.read ?? "", $1.seq ?? 0) }
    }

    public static func parse(_ object: JSONObject) -> RecordEnvelope? {
        guard let bookId = object.string("bookId"),
              let kind = RecordKind(rawValue: object.string("kind") ?? ""),
              let recordId = object.string("id") else { return nil }
        let conflict = object.object("conflict").flatMap(OpenConflict.parse)
        return RecordEnvelope(
            bookId: bookId,
            kind: kind,
            recordId: recordId,
            version: object.int("version") ?? 0,
            baseVersion: object.int("baseVersion") ?? 0,
            deleted: object.bool("deleted") ?? false,
            deviceId: object.string("deviceId"),
            changeId: object.string("changeId"),
            clientTime: object.string("clientTime"),
            seq: object.int("seq"),
            payload: object.object("payload"),
            conflict: conflict
        )
    }
}

public struct PullPage: Equatable, Sendable {
    public var changes: [RecordEnvelope]
    public var cursor: Int
    public var hasMore: Bool
    public var serverId: String

    public static func parse(_ data: Data) throws -> PullPage {
        let object = try JSONSupport.jsonObject(from: data)
        let changes = (object.array("changes") ?? []).compactMap { $0.object.flatMap(RecordEnvelope.parse) }
        return PullPage(
            changes: changes,
            cursor: object.int("cursor") ?? 0,
            hasMore: object.bool("hasMore") ?? false,
            serverId: object.string("serverId") ?? ""
        )
    }
}

public struct BookRegistration: Equatable, Sendable {
    public var status: String
    public var bookId: String
    public var book: RecordEnvelope?

    public static func parse(_ data: Data) throws -> BookRegistration {
        let object = try JSONSupport.jsonObject(from: data)
        let book = object.object("book").flatMap(RecordEnvelope.parse)
        return BookRegistration(
            status: object.string("status") ?? "",
            bookId: object.string("bookId") ?? book?.bookId ?? "",
            book: book
        )
    }
}

public struct BookListItem: Equatable, Sendable {
    public var bookId: String
    public var title: String
    public var filename: String
    public var format: String
    public var docId: String?
    public var sha256: String
    public var size: Int
    public var hasBlob: Bool

    public static func parseList(_ data: Data) throws -> [BookListItem] {
        let object = try JSONSupport.jsonObject(from: data)
        let items = object.array("books") ?? []
        return items.compactMap { item in
            guard let row = item.object, let bookId = row.string("bookId") else { return nil }
            return BookListItem(
                bookId: bookId,
                title: row.string("title") ?? "",
                filename: row.string("filename") ?? "",
                format: row.string("format") ?? "",
                docId: row.string("docId"),
                sha256: row.string("sha256") ?? "",
                size: row.int("size") ?? 0,
                hasBlob: row.bool("hasBlob") ?? false
            )
        }
    }
}

public struct ResolveRequest: Equatable, Sendable {
    public var changeId: String
    public var baseVersion: Int
    public var deleted: Bool
    public var payload: JSONObject?

    public init(changeId: String, baseVersion: Int, deleted: Bool, payload: JSONObject?) {
        self.changeId = changeId
        self.baseVersion = baseVersion
        self.deleted = deleted
        self.payload = payload
    }

    public func jsonObject() -> JSONObject {
        [
            "changeId": .string(changeId),
            "baseVersion": .number(Double(baseVersion)),
            "deleted": .bool(deleted),
            "payload": payload.map(JSONValue.object) ?? .null,
        ]
    }
}

private enum SyncDateFormatters {
    static let lock = NSLock()
    static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    static let wholeSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

func parseDate(_ raw: String?) -> Date? {
    guard let raw, !raw.isEmpty else { return nil }
    SyncDateFormatters.lock.lock()
    defer { SyncDateFormatters.lock.unlock() }
    return SyncDateFormatters.fractional.date(from: raw)
        ?? SyncDateFormatters.wholeSeconds.date(from: raw)
}

func isoNow() -> String {
    ISO8601Clock.fractionalString()
}

public func newChangeId() -> String { IDs.make("c") }
public func newBatchId() -> String { IDs.make("b") }
