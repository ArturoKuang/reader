import Foundation
import ReaderCore

/// Codable wrapper around `ReaderCore.JSONValue` for arbitrary JSON payloads in the E2E wire protocol.
public struct WireJSON: Codable, Equatable, Sendable {
    public var value: JSONValue

    public init(_ value: JSONValue) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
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
        } else if let arr = try? container.decode([WireJSON].self) {
            value = .array(arr.map(\.value))
        } else if let dict = try? container.decode([String: WireJSON].self) {
            value = .object(dict.mapValues(\.value))
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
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
            try container.encode(arr.map(WireJSON.init))
        case .object(let dict):
            try container.encode(dict.mapValues(WireJSON.init))
        }
    }
}

/// Wire command names matching spec §7.5.2.
public enum E2ECommandName: String, Codable, Equatable, Sendable, CaseIterable {
    case tree
    case press
    case click
    case key
    case text
    case menu
    case openBook
    case openURL
    case linkVault
    case selectQuote
    case web
    case signals
    case state
    case snapshot
    case metrics
    case appearance
    case quit
}

/// Envelope sent as one newline-delimited JSON line from `reader-flow` to the in-app driver.
public struct E2ERequestEnvelope: Codable, Equatable, Sendable {
    public var id: String
    public var command: String
    public var params: [String: WireJSON]

    public init(id: String, command: E2ECommandName, params: [String: WireJSON] = [:]) {
        self.id = id
        self.command = command.rawValue
        self.params = params
    }

    public init(id: String, command: String, params: [String: WireJSON] = [:]) {
        self.id = id
        self.command = command
        self.params = params
    }
}

/// Error payload returned inside a failed `E2EResponseEnvelope`.
public struct E2EWireError: Codable, Equatable, Sendable {
    public var code: String
    public var message: String

    public init(code: String = "error", message: String) {
        self.code = code
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let raw = try? single.decode(String.self) {
            self.code = "error"
            self.message = raw
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.code = try container.decodeIfPresent(String.self, forKey: .code) ?? "error"
        self.message = try container.decode(String.self, forKey: .message)
    }

    private enum CodingKeys: String, CodingKey {
        case code, message
    }
}

/// Envelope returned as one newline-delimited JSON line from the in-app driver.
public struct E2EResponseEnvelope: Codable, Equatable, Sendable {
    public var id: String
    public var ok: Bool
    public var result: WireJSON?
    public var error: E2EWireError?

    public init(id: String, ok: Bool, result: WireJSON? = nil, error: E2EWireError? = nil) {
        self.id = id
        self.ok = ok
        self.result = result
        self.error = error
    }
}

public enum E2EDriverError: Error, CustomStringConvertible, Equatable, Sendable {
    case invalidSocketPath(String)
    case insecureSocketPermissions(path: String, mode: UInt16)
    case connectionFailed(path: String, reason: String)
    case ioFailed(String)
    case timeout(command: String, timeoutSeconds: Double)
    case malformedResponse(String)
    case mismatchedResponseID(expected: String, actual: String)
    case remoteError(command: String, code: String, message: String)

    public var description: String {
        switch self {
        case .invalidSocketPath(let path):
            return "Invalid Unix socket path: \(path)"
        case .insecureSocketPermissions(let path, let mode):
            return String(format: "Refusing socket with mode %04o (expected 0600): %@", mode, path)
        case .connectionFailed(let path, let reason):
            return "Failed to connect to E2E driver socket at \(path): \(reason)"
        case .ioFailed(let message):
            return "E2E socket I/O error: \(message)"
        case .timeout(let command, let seconds):
            return "Timed out waiting for driver command '\(command)' after \(String(format: "%.1fs", seconds))"
        case .malformedResponse(let detail):
            return "Malformed driver response: \(detail)"
        case .mismatchedResponseID(let expected, let actual):
            return "Mismatched driver response id: expected \(expected), got \(actual)"
        case .remoteError(let command, let code, let message):
            return "Driver command '\(command)' failed [\(code)]: \(message)"
        }
    }
}

// MARK: - Domain Payloads

public struct ElementRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var center: ElementPoint { ElementPoint(x: x + width / 2.0, y: y + height / 2.0) }
    public var isNonEmpty: Bool { width > 0 && height > 0 }

    public func intersects(_ other: ElementRect) -> Bool {
        guard isNonEmpty, other.isNonEmpty else { return false }
        return x < other.maxX && maxX > other.x && y < other.maxY && maxY > other.y
    }
}

public struct ElementPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ElementNode: Codable, Equatable, Sendable {
    public var ref: String
    public var role: String
    public var title: String?
    public var label: String?
    public var value: String?
    public var identifier: String?
    public var frame: ElementRect
    public var enabled: Bool
    public var focused: Bool
    public var children: [ElementNode]

    public init(
        ref: String,
        role: String,
        title: String? = nil,
        label: String? = nil,
        value: String? = nil,
        identifier: String? = nil,
        frame: ElementRect = ElementRect(x: 0, y: 0, width: 0, height: 0),
        enabled: Bool = true,
        focused: Bool = false,
        children: [ElementNode] = []
    ) {
        self.ref = ref
        self.role = role
        self.title = title
        self.label = label
        self.value = value
        self.identifier = identifier
        self.frame = frame
        self.enabled = enabled
        self.focused = focused
        self.children = children
    }

    private enum CodingKeys: String, CodingKey {
        case ref, role, title, label, value, identifier, frame, enabled, focused, children
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ref = try c.decode(String.self, forKey: .ref)
        role = try c.decode(String.self, forKey: .role)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        value = try c.decodeIfPresent(String.self, forKey: .value)
        identifier = try c.decodeIfPresent(String.self, forKey: .identifier)
        frame = try c.decodeIfPresent(ElementRect.self, forKey: .frame)
            ?? ElementRect(x: 0, y: 0, width: 0, height: 0)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        focused = try c.decodeIfPresent(Bool.self, forKey: .focused) ?? false
        children = try c.decodeIfPresent([ElementNode].self, forKey: .children) ?? []
    }
}

public struct WindowTree: Codable, Equatable, Sendable {
    public var title: String
    public var isKey: Bool
    public var frame: ElementRect
    public var root: ElementNode

    public init(title: String, isKey: Bool, frame: ElementRect, root: ElementNode) {
        self.title = title
        self.isKey = isKey
        self.frame = frame
        self.root = root
    }
}

public struct ElementTreeResult: Codable, Equatable, Sendable {
    public var windows: [WindowTree]

    public init(windows: [WindowTree]) {
        self.windows = windows
    }
}

public enum ClickButton: String, Codable, Equatable, Sendable {
    case left
    case right
}

public enum KeyModifier: String, Codable, Equatable, Sendable, CaseIterable {
    case cmd
    case shift
    case opt
    case ctrl

    public static func parse(_ raw: String) -> KeyModifier? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "cmd", "command", "meta", "super":
            return .cmd
        case "shift":
            return .shift
        case "opt", "option", "alt":
            return .opt
        case "ctrl", "control":
            return .ctrl
        default:
            return nil
        }
    }
}

public enum AppearanceMode: String, Codable, Equatable, Sendable {
    case light
    case dark
}

public struct PressResult: Codable, Equatable, Sendable {
    public var performed: String

    public init(performed: String) {
        self.performed = performed
    }
}

public struct ClickResult: Codable, Equatable, Sendable {
    public var clicked: Bool

    public init(clicked: Bool) {
        self.clicked = clicked
    }
}

public struct KeyResult: Codable, Equatable, Sendable {
    public var sent: Bool

    public init(sent: Bool) {
        self.sent = sent
    }
}

public struct TextResult: Codable, Equatable, Sendable {
    public var inserted: Bool

    public init(inserted: Bool) {
        self.inserted = inserted
    }
}

public struct MenuResult: Codable, Equatable, Sendable {
    public var invoked: Bool
    public var title: String?

    public init(invoked: Bool, title: String? = nil) {
        self.invoked = invoked
        self.title = title
    }
}

public struct OpenBookResult: Codable, Equatable, Sendable {
    public var opened: Bool
    public var path: String
    public var error: String?

    public init(opened: Bool, path: String, error: String? = nil) {
        self.opened = opened
        self.path = path
        self.error = error
    }
}

public struct OpenURLResult: Codable, Equatable, Sendable {
    public var opened: Bool
    public var url: String

    public init(opened: Bool, url: String) {
        self.opened = opened
        self.url = url
    }
}

public struct LinkVaultResult: Codable, Equatable, Sendable {
    public var linked: Bool
    public var path: String
    public var notice: String?

    public init(linked: Bool, path: String, notice: String? = nil) {
        self.linked = linked
        self.path = path
        self.notice = notice
    }
}

public struct SelectQuoteResult: Codable, Equatable, Sendable {
    public var selected: Bool
    public var matchedText: String?
    public var page: Int?

    public init(selected: Bool, matchedText: String? = nil, page: Int? = nil) {
        self.selected = selected
        self.matchedText = matchedText
        self.page = page
    }
}

public struct WebQueryResult: Codable, Equatable, Sendable {
    public var value: WireJSON

    public init(value: WireJSON) {
        self.value = value
    }

    public init(json: JSONValue) {
        self.value = WireJSON(json)
    }
}

public struct SignalEvent: Codable, Equatable, Sendable {
    public var seq: Int
    public var name: String
    public var timestamp: Double
    public var info: [String: WireJSON]

    public init(seq: Int, name: String, timestamp: Double = 0, info: [String: WireJSON] = [:]) {
        self.seq = seq
        self.name = name
        self.timestamp = timestamp
        self.info = info
    }

    private enum CodingKeys: String, CodingKey {
        case seq, name, timestamp, info
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seq = try c.decode(Int.self, forKey: .seq)
        name = try c.decode(String.self, forKey: .name)
        timestamp = try c.decodeIfPresent(Double.self, forKey: .timestamp) ?? 0
        info = try c.decodeIfPresent([String: WireJSON].self, forKey: .info) ?? [:]
    }
}

public struct SignalsResult: Codable, Equatable, Sendable {
    public var latestSeq: Int
    public var signals: [SignalEvent]

    public init(latestSeq: Int, signals: [SignalEvent]) {
        self.latestSeq = latestSeq
        self.signals = signals
    }
}

public struct IdleState: Codable, Equatable, Sendable {
    public var settled: Bool
    public var mainRunLoopIdleMs: Double
    public var webLoading: Bool
    public var animating: Bool

    public init(
        settled: Bool = true,
        mainRunLoopIdleMs: Double = 100,
        webLoading: Bool = false,
        animating: Bool = false
    ) {
        self.settled = settled
        self.mainRunLoopIdleMs = mainRunLoopIdleMs
        self.webLoading = webLoading
        self.animating = animating
    }

    public var isSettled: Bool {
        settled && mainRunLoopIdleMs >= 100 && !webLoading && !animating
    }
}

public struct WindowInfo: Codable, Equatable, Sendable {
    public var title: String
    public var isKey: Bool
    public var isVisible: Bool
    public var frame: ElementRect

    public init(title: String, isKey: Bool, isVisible: Bool = true, frame: ElementRect) {
        self.title = title
        self.isKey = isKey
        self.isVisible = isVisible
        self.frame = frame
    }
}

public struct DocumentState: Codable, Equatable, Sendable {
    public var bookPath: String
    public var kind: String
    public var page: Int
    public var pageCount: Int
    public var highlights: Int
    public var notes: Int
    public var words: Int
    public var marks: Int
    public var bookmarks: Int
    public var sidecarFolder: String?
    public var storageMode: String?
    public var isDirty: Bool
    public var error: String?
    public var firstHighlightID: String?
    public var lastHighlightID: String?
    public var needsReanchor: Bool?
    public var notice: String?

    public init(
        bookPath: String,
        kind: String,
        page: Int = 1,
        pageCount: Int = 1,
        highlights: Int = 0,
        notes: Int = 0,
        words: Int = 0,
        marks: Int = 0,
        bookmarks: Int = 0,
        sidecarFolder: String? = nil,
        storageMode: String? = nil,
        isDirty: Bool = false,
        error: String? = nil,
        firstHighlightID: String? = nil,
        lastHighlightID: String? = nil,
        needsReanchor: Bool? = nil,
        notice: String? = nil
    ) {
        self.bookPath = bookPath
        self.kind = kind
        self.page = page
        self.pageCount = pageCount
        self.highlights = highlights
        self.notes = notes
        self.words = words
        self.marks = marks
        self.bookmarks = bookmarks
        self.sidecarFolder = sidecarFolder
        self.storageMode = storageMode
        self.isDirty = isDirty
        self.error = error
        self.firstHighlightID = firstHighlightID
        self.lastHighlightID = lastHighlightID
        self.needsReanchor = needsReanchor
        self.notice = notice
    }

    private enum CodingKeys: String, CodingKey {
        case bookPath, kind, page, pageCount, highlights, notes, words, marks, bookmarks
        case sidecarFolder, storageMode, isDirty, error
        case firstHighlightID, lastHighlightID, needsReanchor, notice
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookPath = try c.decode(String.self, forKey: .bookPath)
        kind = try c.decode(String.self, forKey: .kind)
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 1
        pageCount = try c.decodeIfPresent(Int.self, forKey: .pageCount) ?? 0
        highlights = try c.decodeIfPresent(Int.self, forKey: .highlights) ?? 0
        notes = try c.decodeIfPresent(Int.self, forKey: .notes) ?? 0
        words = try c.decodeIfPresent(Int.self, forKey: .words) ?? 0
        marks = try c.decodeIfPresent(Int.self, forKey: .marks) ?? 0
        bookmarks = try c.decodeIfPresent(Int.self, forKey: .bookmarks) ?? 0
        sidecarFolder = try c.decodeIfPresent(String.self, forKey: .sidecarFolder)
        storageMode = try c.decodeIfPresent(String.self, forKey: .storageMode)
        isDirty = try c.decodeIfPresent(Bool.self, forKey: .isDirty) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
        firstHighlightID = try c.decodeIfPresent(String.self, forKey: .firstHighlightID)
        lastHighlightID = try c.decodeIfPresent(String.self, forKey: .lastHighlightID)
        needsReanchor = try c.decodeIfPresent(Bool.self, forKey: .needsReanchor)
        notice = try c.decodeIfPresent(String.self, forKey: .notice)
    }
}

public struct AppState: Codable, Equatable, Sendable {
    public var pid: Int32?
    public var appearance: AppearanceMode?
    public var idle: IdleState
    public var windows: [WindowInfo]
    public var documents: [DocumentState]
    public var lastError: String?
    public var panes: Int?
    public var activePane: Int?
    public var ttsStatus: String?
    public var syncState: String?

    public init(
        pid: Int32? = nil,
        appearance: AppearanceMode? = nil,
        idle: IdleState = IdleState(),
        windows: [WindowInfo] = [],
        documents: [DocumentState] = [],
        lastError: String? = nil,
        panes: Int? = nil,
        activePane: Int? = nil,
        ttsStatus: String? = nil,
        syncState: String? = nil
    ) {
        self.pid = pid
        self.appearance = appearance
        self.idle = idle
        self.windows = windows
        self.documents = documents
        self.lastError = lastError
        self.panes = panes
        self.activePane = activePane
        self.ttsStatus = ttsStatus
        self.syncState = syncState
    }

    private enum CodingKeys: String, CodingKey {
        case pid, appearance, idle, windows, documents
        case lastError, panes, activePane, ttsStatus, syncState
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pid = try c.decodeIfPresent(Int32.self, forKey: .pid)
        appearance = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearance)
        idle = try c.decodeIfPresent(IdleState.self, forKey: .idle) ?? IdleState()
        windows = try c.decodeIfPresent([WindowInfo].self, forKey: .windows) ?? []
        documents = try c.decodeIfPresent([DocumentState].self, forKey: .documents) ?? []
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        panes = try c.decodeIfPresent(Int.self, forKey: .panes)
        activePane = try c.decodeIfPresent(Int.self, forKey: .activePane)
        ttsStatus = try c.decodeIfPresent(String.self, forKey: .ttsStatus)
        syncState = try c.decodeIfPresent(String.self, forKey: .syncState)
    }
}

public struct WindowSnapshot: Codable, Equatable, Sendable {
    public var window: String
    public var pngBase64: String

    public init(window: String, pngBase64: String) {
        self.window = window
        self.pngBase64 = pngBase64
    }
}

public struct SnapshotResult: Codable, Equatable, Sendable {
    public var snapshots: [WindowSnapshot]

    public init(snapshots: [WindowSnapshot]) {
        self.snapshots = snapshots
    }
}

public struct TimingMetric: Codable, Equatable, Sendable {
    public var name: String
    public var durationMs: Double
    public var timestamp: Double
    public var document: String?
    public var info: [String: String]?

    public init(
        name: String,
        durationMs: Double,
        timestamp: Double = 0,
        document: String? = nil,
        info: [String: String]? = nil
    ) {
        self.name = name
        self.durationMs = durationMs
        self.timestamp = timestamp
        self.document = document
        self.info = info
    }
}

public struct ProcessFootprint: Codable, Equatable, Sendable {
    public var pid: Int32
    public var name: String
    public var role: String
    public var footprintBytes: UInt64
    public var residentBytes: UInt64?

    public init(pid: Int32, name: String, role: String = "app", footprintBytes: UInt64, residentBytes: UInt64? = nil) {
        self.pid = pid
        self.name = name
        self.role = role
        self.footprintBytes = footprintBytes
        self.residentBytes = residentBytes
    }
}

public struct MetricsSnapshot: Codable, Equatable, Sendable {
    public var timings: [TimingMetric]
    public var processes: [ProcessFootprint]
    public var domNodeCount: Int?
    public var highlightElementCount: Int?

    public init(
        timings: [TimingMetric] = [],
        processes: [ProcessFootprint] = [],
        domNodeCount: Int? = nil,
        highlightElementCount: Int? = nil
    ) {
        self.timings = timings
        self.processes = processes
        self.domNodeCount = domNodeCount
        self.highlightElementCount = highlightElementCount
    }

    private enum CodingKeys: String, CodingKey {
        case timings, processes, domNodeCount, highlightElementCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timings = try c.decodeIfPresent([TimingMetric].self, forKey: .timings) ?? []
        processes = try c.decodeIfPresent([ProcessFootprint].self, forKey: .processes) ?? []
        domNodeCount = try c.decodeIfPresent(Int.self, forKey: .domNodeCount)
        highlightElementCount = try c.decodeIfPresent(Int.self, forKey: .highlightElementCount)
    }
}

public struct AppearanceResult: Codable, Equatable, Sendable {
    public var mode: AppearanceMode

    public init(mode: AppearanceMode) {
        self.mode = mode
    }
}

public struct QuitResult: Codable, Equatable, Sendable {
    public var quitting: Bool

    public init(quitting: Bool) {
        self.quitting = quitting
    }
}

// MARK: - Driver Protocol

/// Abstraction over the in-app E2E driver (spec §7.5.2 and §7.5.8).
public protocol E2EDriver: Sendable {
    func tree(window: String?) throws -> ElementTreeResult
    func press(ref: String) throws -> PressResult
    func click(ref: String?, point: ElementPoint?, window: String?, count: Int, button: ClickButton) throws -> ClickResult
    func key(key: String, modifiers: [KeyModifier]) throws -> KeyResult
    func text(string: String) throws -> TextResult
    func menu(path: [String]) throws -> MenuResult
    func openBook(path: String) throws -> OpenBookResult
    func openURL(url: String) throws -> OpenURLResult
    func linkVault(path: String) throws -> LinkVaultResult
    func selectQuote(quote: String, prefix: String?, suffix: String?, occurrence: Int?) throws -> SelectQuoteResult
    func web(script: String, window: String?) throws -> WebQueryResult
    func signals(since: Int) throws -> SignalsResult
    func state() throws -> AppState
    func snapshot(window: String?) throws -> SnapshotResult
    func metrics() throws -> MetricsSnapshot
    func metrics(timingsOnly: Bool) throws -> MetricsSnapshot
    func appearance(mode: AppearanceMode) throws -> AppearanceResult
    func quit() throws -> QuitResult
}

public extension E2EDriver {
    func metrics(timingsOnly: Bool) throws -> MetricsSnapshot {
        try metrics()
    }
}
