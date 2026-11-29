#if READER_E2E
import Foundation
import ReaderCore

/// Codable wrapper around `ReaderCore.JSONValue` matching `ReaderE2ECore.WireJSON`.
struct E2EWireJSON: Codable, Equatable, Sendable {
    var value: JSONValue

    init(_ value: JSONValue) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = .null
        } else if let flag = try? container.decode(Bool.self) {
            value = .bool(flag)
        } else if let intVal = try? container.decode(Int.self) {
            value = .number(Double(intVal))
        } else if let doubleVal = try? container.decode(Double.self) {
            value = .number(doubleVal)
        } else if let str = try? container.decode(String.self) {
            value = .string(str)
        } else if let arr = try? container.decode([E2EWireJSON].self) {
            value = .array(arr.map(\.value))
        } else if let dict = try? container.decode([String: E2EWireJSON].self) {
            value = .object(dict.mapValues(\.value))
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case .null:
            try container.encodeNil()
        case .bool(let flag):
            try container.encode(flag)
        case .number(let num):
            if num.isFinite, num.rounded() == num, abs(num) <= 9_007_199_254_740_992.0 {
                try container.encode(Int(num))
            } else {
                try container.encode(num)
            }
        case .string(let str):
            try container.encode(str)
        case .array(let arr):
            try container.encode(arr.map(E2EWireJSON.init))
        case .object(let dict):
            try container.encode(dict.mapValues(E2EWireJSON.init))
        }
    }

    static func fromEncodable<T: Encodable>(_ item: T) throws -> E2EWireJSON {
        let encoder = JSONEncoder()
        let data = try encoder.encode(item)
        return try JSONDecoder().decode(E2EWireJSON.self, from: data)
    }

    static func fromAny(_ raw: Any?) -> E2EWireJSON {
        guard let raw, !(raw is NSNull) else { return E2EWireJSON(.null) }
        if let num = raw as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return E2EWireJSON(.bool(num.boolValue))
            }
            return E2EWireJSON(.number(num.doubleValue))
        }
        if let str = raw as? String {
            return E2EWireJSON(.string(str))
        }
        if let arr = raw as? [Any] {
            return E2EWireJSON(.array(arr.map { fromAny($0).value }))
        }
        if let dict = raw as? [String: Any] {
            return E2EWireJSON(.object(dict.mapValues { fromAny($0).value }))
        }
        return E2EWireJSON(.string(String(describing: raw)))
    }
}

struct E2ERequestEnvelope: Codable, Sendable {
    var id: String
    var command: String
    var params: [String: E2EWireJSON]

    private enum CodingKeys: String, CodingKey {
        case id, command, params
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        command = try c.decode(String.self, forKey: .command)
        params = try c.decodeIfPresent([String: E2EWireJSON].self, forKey: .params) ?? [:]
    }
}

struct E2EWireError: Codable, Sendable {
    var code: String
    var message: String
}

struct E2EResponseEnvelope: Codable, Sendable {
    var id: String
    var ok: Bool
    var result: E2EWireJSON?
    var error: E2EWireError?
}

struct E2EDriverCommandError: Error, Sendable {
    var code: String
    var message: String
}

// MARK: - Domain Payloads (matching ReaderE2ECore/DriverProtocol.swift)

struct E2EElementRect: Codable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(rect: NSRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

struct E2EElementPoint: Codable, Sendable {
    var x: Double
    var y: Double
}

struct E2EElementNode: Codable, Sendable {
    var ref: String
    var role: String
    var title: String?
    var label: String?
    var value: String?
    var identifier: String?
    var frame: E2EElementRect
    var enabled: Bool
    var focused: Bool
    var children: [E2EElementNode]
}

struct E2EWindowTree: Codable, Sendable {
    var title: String
    var isKey: Bool
    var frame: E2EElementRect
    var root: E2EElementNode
}

struct E2EElementTreeResult: Codable, Sendable {
    var windows: [E2EWindowTree]
}

struct E2EPressResult: Codable, Sendable {
    var performed: String
}

struct E2EClickResult: Codable, Sendable {
    var clicked: Bool
}

struct E2EKeyResult: Codable, Sendable {
    var sent: Bool
}

struct E2ETextResult: Codable, Sendable {
    var inserted: Bool
}

struct E2EMenuResult: Codable, Sendable {
    var invoked: Bool
    var title: String?
}

struct E2EOpenBookResult: Codable, Sendable {
    var opened: Bool
    var path: String
    var error: String?
}

struct E2EOpenURLResult: Codable, Sendable {
    var opened: Bool
    var url: String
}

struct E2ELinkVaultResult: Codable, Sendable {
    var linked: Bool
    var path: String
    var notice: String?
}

struct E2ESelectQuoteResult: Codable, Sendable {
    var selected: Bool
    var matchedText: String?
    var page: Int?
}

struct E2EWebQueryResult: Codable, Sendable {
    var value: E2EWireJSON
}

struct E2ESignalEvent: Codable, Sendable {
    var seq: Int
    var name: String
    var timestamp: Double
    var info: [String: E2EWireJSON]
}

struct E2ESignalsResult: Codable, Sendable {
    var latestSeq: Int
    var signals: [E2ESignalEvent]
}

struct E2EIdleState: Codable, Sendable {
    var settled: Bool
    var mainRunLoopIdleMs: Double
    var webLoading: Bool
    var animating: Bool
}

struct E2EWindowInfo: Codable, Sendable {
    var title: String
    var isKey: Bool
    var isVisible: Bool
    var frame: E2EElementRect
}

struct E2EDocumentState: Codable, Sendable {
    var bookPath: String
    var kind: String
    var page: Int
    var pageCount: Int
    var highlights: Int
    var notes: Int
    var words: Int
    var marks: Int
    var bookmarks: Int
    var sidecarFolder: String?
    var storageMode: String?
    var isDirty: Bool
    var error: String?
    var firstHighlightID: String?
    var lastHighlightID: String?
    var needsReanchor: Bool?
    var notice: String?
}

struct E2EAppState: Codable, Sendable {
    var pid: Int32?
    var appearance: String?
    var idle: E2EIdleState
    var windows: [E2EWindowInfo]
    var documents: [E2EDocumentState]
    var lastError: String?
    var panes: Int?
    var activePane: Int?
    var ttsStatus: String?
    var syncState: String?
}

struct E2EWindowSnapshot: Codable, Sendable {
    var window: String
    var pngBase64: String
}

struct E2ESnapshotResult: Codable, Sendable {
    var snapshots: [E2EWindowSnapshot]
}

struct E2ETimingMetric: Codable, Sendable {
    var name: String
    var durationMs: Double
    var timestamp: Double
    var document: String?
    var info: [String: String]?
}

struct E2EProcessFootprint: Codable, Sendable {
    var pid: Int32
    var name: String
    var role: String
    var footprintBytes: UInt64
    var residentBytes: UInt64?
}

struct E2EMetricsSnapshot: Codable, Sendable {
    var timings: [E2ETimingMetric]
    var processes: [E2EProcessFootprint]
    var domNodeCount: Int?
    var highlightElementCount: Int?
}

struct E2EAppearanceResult: Codable, Sendable {
    var mode: String
}

struct E2EQuitResult: Codable, Sendable {
    var quitting: Bool
}
#endif
