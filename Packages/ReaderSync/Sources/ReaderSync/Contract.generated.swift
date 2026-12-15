// Generated from docs/sync-design/tools/make_schemas.py by Scripts/gen-contract.py. Do not edit by hand.
import Foundation

public enum RecordKind: String, Equatable, Hashable, Sendable, CaseIterable {
    case book, highlight, note, word, lookup, position
}

public enum SyncBookFormat: String, Equatable, Hashable, Sendable, CaseIterable {
    case pdf, epub, markdown
}

public struct PDFPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum SyncContractSchema {
    public static let highlightColorMin = 1
    public static let highlightColorMax = 6
    public static let envelopeRequiredKeys: Set<String> = ["bookId", "deleted", "id", "kind", "payload", "version"]
    public static let envelopeAllowedKeys: Set<String> = ["baseVersion", "bookId", "changeId", "clientTime", "conflict", "deleted", "deviceId", "id", "kind", "payload", "seq", "version"]
    public static let conflictRequiredKeys: Set<String> = ["base", "baseVersion", "bookId", "conflictId", "id", "kind", "openedSeq", "sides"]
    public static let conflictAllowedKeys: Set<String> = ["base", "baseVersion", "bookId", "conflictId", "id", "kind", "openedSeq", "sides"]

    public static func requiredKeys(for kind: RecordKind) -> Set<String> {
        switch kind {
        case .book: return ["currentSha256", "extras", "filename", "files", "format", "title"]
        case .highlight: return ["color", "extras", "prefix", "quote", "suffix"]
        case .note: return ["ai", "body", "extras", "prefix", "quote", "scope", "suffix"]
        case .word: return ["definition", "extras", "learned", "word"]
        case .lookup: return ["date", "extras", "prefix", "quote", "sentence", "suffix", "wordId"]
        case .position: return ["bookId", "deviceId", "extras", "locator"]
        }
    }

    public static func allowedKeys(for kind: RecordKind) -> Set<String> {
        switch kind {
        case .book: return ["currentSha256", "docId", "extras", "filename", "files", "format", "title"]
        case .highlight: return ["cfi", "color", "extras", "noteId", "page", "prefix", "quote", "rects", "section", "suffix"]
        case .note: return ["ai", "body", "cfi", "created", "extras", "highlightId", "page", "prefix", "provider", "quote", "scope", "section", "suffix", "updated"]
        case .word: return ["definition", "explanation", "explanationProvider", "extras", "learned", "partOfSpeech", "pronunciation", "word"]
        case .lookup: return ["cfi", "date", "extras", "page", "prefix", "quote", "section", "sentence", "suffix", "wordId"]
        case .position: return ["bookId", "deviceId", "extras", "locator"]
        }
    }
}
