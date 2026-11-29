import Foundation
import ReaderCore

public enum ConflictChoice: Equatable, Sendable {
    case keepSide(Int)
    case combineNotes(body: String)
}

/// Mutually exclusive winning record to project into the Mac vault after resolving a conflict.
/// Eliminates the illegal `(highlight != nil && note != nil)` or `(deleted && highlight != nil)` states.
public enum ResolvedProjection: Equatable, Sendable {
    case highlight(HighlightEntry)
    case note(NoteEntry)
    case deleted(kind: RecordKind, recordId: String)
    case record(kind: RecordKind, recordId: String, payload: JSONObject)
}

public struct PreparedResolution: Equatable, Sendable {
    public var conflictId: String
    public var request: ResolveRequest
    /// Winning projection into the Mac vault. Never a conflict-copy file.
    public var projection: ResolvedProjection

    public var highlight: HighlightEntry? {
        if case .highlight(let entry) = projection { return entry }
        return nil
    }

    public var note: NoteEntry? {
        if case .note(let entry) = projection { return entry }
        return nil
    }
}

public enum ConflictResolution {
    /// Build a resolve request. Combining notes keeps the Mac side's highlight color when both sides have one.
    public static func prepare(
        conflict: OpenConflict,
        choice: ConflictChoice,
        macDeviceIds: Set<String>,
        changeId: String = newChangeId()
    ) throws -> PreparedResolution {
        guard !conflict.sides.isEmpty else {
            throw SyncAPIError(status: 0, code: .badRequest, message: "conflict has no sides")
        }
        // Resolve writes head+1; baseVersion must be the current head, not the ancestor.
        let headVersion = currentHeadVersion(conflict)
        switch choice {
        case .keepSide(let index):
            guard conflict.sides.indices.contains(index) else {
                throw SyncAPIError(status: 0, code: .badRequest, message: "that version is gone")
            }
            let side = conflict.sides[index]
            return PreparedResolution(
                conflictId: conflict.conflictId,
                request: ResolveRequest(changeId: changeId, baseVersion: headVersion, deleted: side.deleted, payload: side.payload),
                projection: projection(from: conflict, payload: side.payload, deleted: side.deleted)
            )
        case .combineNotes(let body):
            guard conflict.kind == .note || conflict.kind == .highlight else {
                throw SyncAPIError(status: 0, code: .badRequest, message: "combining is only supported for notes and highlights")
            }
            let mac = conflict.sides.first { macDeviceIds.contains($0.deviceId) && !$0.deleted && $0.payload != nil }
            let fallback = conflict.sides.first { !$0.deleted && $0.payload != nil }
            var payload = mac?.payload ?? fallback?.payload ?? conflict.basePayload ?? [:]
            payload["body"] = .string(body)
            if payload["extras"] == nil { payload["extras"] = .object([:]) }
            // Combined note saves with the Mac highlight color (Designer spec).
            if conflict.kind == .highlight, payload["color"] == nil, let color = macColor(from: conflict, macDeviceIds: macDeviceIds) {
                payload["color"] = .number(Double(color))
            }
            return PreparedResolution(
                conflictId: conflict.conflictId,
                request: ResolveRequest(changeId: changeId, baseVersion: headVersion, deleted: false, payload: payload),
                projection: projection(from: conflict, payload: payload, deleted: false)
            )
        }
    }

    public static func defaultCombinedBody(conflict: OpenConflict, macDeviceIds: Set<String>) -> String {
        let mac = conflict.sides.first { macDeviceIds.contains($0.deviceId) }
        let other = conflict.sides.first { side in !macDeviceIds.contains(side.deviceId) } ?? conflict.sides.last
        let left = string(mac?.payload, "body")
        let right = string(other?.payload, "body")
        switch (left.isEmpty, right.isEmpty) {
        case (true, true): return ""
        case (false, true): return left
        case (true, false): return right
        default: return left + "\n" + right
        }
    }

    public static func display(side: ConflictSide, devices: [PairedDevice]) -> (name: String, time: String, color: Int, colorName: String, note: String, deleted: Bool) {
        let device = devices.first { $0.deviceId == side.deviceId }
        let color = side.payload?.int("color") ?? HighlightColor.yellow.rawValue
        return (
            name: device?.name ?? side.deviceId,
            time: formatTime(side.clientTime),
            color: color,
            colorName: RecordAdapter.highlightColorName(color),
            note: string(side.payload, "body").isEmpty ? string(side.payload, "quote") : string(side.payload, "body"),
            deleted: side.deleted
        )
    }

    public static func currentHeadVersion(_ conflict: OpenConflict) -> Int {
        if let head = conflict.sides.compactMap(\.version).max() {
            return head
        }
        return max(conflict.baseVersion, 1)
    }

    private static func projection(from conflict: OpenConflict, payload: JSONObject?, deleted: Bool) -> ResolvedProjection {
        guard !deleted, let payload else {
            return .deleted(kind: conflict.kind, recordId: conflict.recordId)
        }
        switch conflict.kind {
        case .highlight:
            return .highlight(RecordAdapter.highlight(from: payload, id: conflict.recordId))
        case .note:
            return .note(RecordAdapter.note(from: payload, id: conflict.recordId))
        case .word, .lookup, .position, .book:
            return .record(kind: conflict.kind, recordId: conflict.recordId, payload: payload)
        }
    }

    private static func macColor(from conflict: OpenConflict, macDeviceIds: Set<String>) -> Int? {
        conflict.sides.first { macDeviceIds.contains($0.deviceId) }?.payload?.int("color")
    }

    private static func string(_ payload: JSONObject?, _ key: String) -> String {
        payload?.string(key) ?? ""
    }

    private static let timeFormatterLock = NSLock()
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static func formatTime(_ raw: String?) -> String {
        guard let date = parseDate(raw) else { return raw ?? "" }
        timeFormatterLock.lock()
        defer { timeFormatterLock.unlock() }
        return timeFormatter.string(from: date)
    }
}
