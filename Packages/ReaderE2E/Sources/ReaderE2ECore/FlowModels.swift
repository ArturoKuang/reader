import Foundation
import ReaderCore

public struct FlowHeader: Equatable, Sendable {
    public var appId: String?
    public var name: String?
    public var tags: [String]
    public var books: BooksFilter?
    public var storage: [StorageMode]?
    public var env: [String: String]

    public init(
        appId: String? = nil,
        name: String? = nil,
        tags: [String] = [],
        books: BooksFilter? = nil,
        storage: [StorageMode]? = nil,
        env: [String: String] = [:]
    ) {
        self.appId = appId
        self.name = name
        self.tags = tags
        self.books = books
        self.storage = storage
        self.env = env
    }
}

public struct FlowFile: Equatable, Sendable {
    public var sourcePath: String
    public var header: FlowHeader
    public var steps: [FlowStep]

    public init(sourcePath: String, header: FlowHeader = FlowHeader(), steps: [FlowStep]) {
        self.sourcePath = sourcePath
        self.header = header
        self.steps = steps
    }
}

public struct WebSelector: Equatable, Sendable {
    public var highlights: Int?
    public var selector: String?
    public var count: Int?
    public var text: String?
    public var script: String?
    public var equals: WireJSON?

    public init(
        highlights: Int? = nil,
        selector: String? = nil,
        count: Int? = nil,
        text: String? = nil,
        script: String? = nil,
        equals: WireJSON? = nil
    ) {
        self.highlights = highlights
        self.selector = selector
        self.count = count
        self.text = text
        self.script = script
        self.equals = equals
    }

    public func resolving(_ substitute: (String) -> String) -> WebSelector {
        WebSelector(
            highlights: highlights,
            selector: selector.map(substitute),
            count: count,
            text: text.map(substitute),
            script: script.map(substitute),
            equals: equals
        )
    }
}

public final class SelectorBox: Equatable, Sendable {
    public let selector: Selector

    public init(_ selector: Selector) {
        self.selector = selector
    }

    public static func == (lhs: SelectorBox, rhs: SelectorBox) -> Bool {
        lhs.selector == rhs.selector
    }
}

public struct Selector: Equatable, Sendable, CustomStringConvertible {
    public var text: String?
    public var id: String?
    public var index: Int?
    public var childOf: SelectorBox?
    public var window: String?
    public var menu: [String]?
    public var web: WebSelector?
    public var role: String?
    public var enabled: Bool?
    public var focused: Bool?
    public var optional: Bool

    public init(
        text: String? = nil,
        id: String? = nil,
        index: Int? = nil,
        childOf: Selector? = nil,
        window: String? = nil,
        menu: [String]? = nil,
        web: WebSelector? = nil,
        role: String? = nil,
        enabled: Bool? = nil,
        focused: Bool? = nil,
        optional: Bool = false
    ) {
        self.text = text
        self.id = id
        self.index = index
        self.childOf = childOf.map(SelectorBox.init)
        self.window = window
        self.menu = menu
        self.web = web
        self.role = role
        self.enabled = enabled
        self.focused = focused
        self.optional = optional
    }

    public var isEmpty: Bool {
        text == nil && id == nil && childOf == nil && menu == nil && web == nil && role == nil && enabled == nil && focused == nil
    }

    public func resolving(_ substitute: (String) -> String) -> Selector {
        Selector(
            text: text.map(substitute),
            id: id.map(substitute),
            index: index,
            childOf: childOf?.selector.resolving(substitute),
            window: window.map(substitute),
            menu: menu?.map(substitute),
            web: web?.resolving(substitute),
            role: role.map(substitute),
            enabled: enabled,
            focused: focused,
            optional: optional
        )
    }

    public var description: String {
        var parts: [String] = []
        if let id { parts.append("id=\(id)") }
        if let text { parts.append("text=/\(text)/") }
        if let role { parts.append("role=\(role)") }
        if let index { parts.append("index=\(index)") }
        if let window { parts.append("window=\(window)") }
        if let menu { parts.append("menu=\(menu.joined(separator: " > "))") }
        if let web { parts.append("web=\(web)") }
        if let childOf { parts.append("childOf=(\(childOf.selector))") }
        if let enabled { parts.append("enabled=\(enabled)") }
        if let focused { parts.append("focused=\(focused)") }
        return parts.joined(separator: ", ")
    }
}

public struct FlowCondition: Equatable, Sendable {
    public var formats: [BookFormat]?
    public var storages: [StorageMode]?
    public var visible: Selector?
    public var notVisible: Selector?
    public var isTrue: String?
    public var platform: String?

    public init(
        formats: [BookFormat]? = nil,
        storages: [StorageMode]? = nil,
        visible: Selector? = nil,
        notVisible: Selector? = nil,
        isTrue: String? = nil,
        platform: String? = nil
    ) {
        self.formats = formats
        self.storages = storages
        self.visible = visible
        self.notVisible = notVisible
        self.isTrue = isTrue
        self.platform = platform
    }
}

public enum ScrollDirection: String, Equatable, Sendable {
    case down
    case up
    case left
    case right

    public var keyName: String {
        switch self {
        case .down: return "pageDown"
        case .up: return "pageUp"
        case .left: return "left"
        case .right: return "right"
        }
    }
}

public struct SidecarAssertion: Equatable, Sendable {
    public var highlights: Int?
    public var notes: Int?
    public var words: Int?
    public var marks: Int?
    public var bookmarks: Int?
    public var highlightColor: Int?
    public var quote: String?
    public var noteBody: String?
    public var word: String?
    public var bookmarkTitle: String?
    public var path: String?
    public var exists: Bool?

    public init(
        highlights: Int? = nil,
        notes: Int? = nil,
        words: Int? = nil,
        marks: Int? = nil,
        bookmarks: Int? = nil,
        highlightColor: Int? = nil,
        quote: String? = nil,
        noteBody: String? = nil,
        word: String? = nil,
        bookmarkTitle: String? = nil,
        path: String? = nil,
        exists: Bool? = nil
    ) {
        self.highlights = highlights
        self.notes = notes
        self.words = words
        self.marks = marks
        self.bookmarks = bookmarks
        self.highlightColor = highlightColor
        self.quote = quote
        self.noteBody = noteBody
        self.word = word
        self.bookmarkTitle = bookmarkTitle
        self.path = path
        self.exists = exists
    }
}

public struct StateAssertion: Equatable, Sendable {
    public var windows: Int?
    public var documents: Int?
    public var kind: String?
    public var page: Int?
    public var pageCount: Int?
    public var highlights: Int?
    public var notes: Int?
    public var words: Int?
    public var marks: Int?
    public var bookmarks: Int?
    public var storageMode: String?
    public var isDirty: Bool?
    public var error: String?
    public var appearance: AppearanceMode?
    public var panes: Int?
    public var activePane: Int?
    public var ttsStatus: String?
    public var syncState: String?
    public var needsReanchor: Bool?
    public var notice: String?

    public init(
        windows: Int? = nil,
        documents: Int? = nil,
        kind: String? = nil,
        page: Int? = nil,
        pageCount: Int? = nil,
        highlights: Int? = nil,
        notes: Int? = nil,
        words: Int? = nil,
        marks: Int? = nil,
        bookmarks: Int? = nil,
        storageMode: String? = nil,
        isDirty: Bool? = nil,
        error: String? = nil,
        appearance: AppearanceMode? = nil,
        panes: Int? = nil,
        activePane: Int? = nil,
        ttsStatus: String? = nil,
        syncState: String? = nil,
        needsReanchor: Bool? = nil,
        notice: String? = nil
    ) {
        self.windows = windows
        self.documents = documents
        self.kind = kind
        self.page = page
        self.pageCount = pageCount
        self.highlights = highlights
        self.notes = notes
        self.words = words
        self.marks = marks
        self.bookmarks = bookmarks
        self.storageMode = storageMode
        self.isDirty = isDirty
        self.error = error
        self.appearance = appearance
        self.panes = panes
        self.activePane = activePane
        self.ttsStatus = ttsStatus
        self.syncState = syncState
        self.needsReanchor = needsReanchor
        self.notice = notice
    }
}

public struct SyncServerAssertion: Equatable, Sendable {
    public var url: String?
    public var minRecords: Int?
    public var minBooks: Int?
    public var minDevices: Int?
    public var minSeq: Int?
    public var minBlobs: Int?
    public var minHighlights: Int?
    public var highlightQuoteContains: String?
    public var maxValidationFailures: Int

    public init(
        url: String? = nil,
        minRecords: Int? = nil,
        minBooks: Int? = nil,
        minDevices: Int? = nil,
        minSeq: Int? = nil,
        minBlobs: Int? = nil,
        minHighlights: Int? = nil,
        highlightQuoteContains: String? = nil,
        maxValidationFailures: Int = 0
    ) {
        self.url = url
        self.minRecords = minRecords
        self.minBooks = minBooks
        self.minDevices = minDevices
        self.minSeq = minSeq
        self.minBlobs = minBlobs
        self.minHighlights = minHighlights
        self.highlightQuoteContains = highlightQuoteContains
        self.maxValidationFailures = maxValidationFailures
    }
}

public enum EditBookOperation: Equatable, Sendable {
    case variant(String)
    case replaceWith(String)
    case append(String)
    case replaceText(target: String, replacement: String)
}

public struct RepeatWhileCondition: Equatable, Sendable {
    public var visible: Selector?
    public var notVisible: Selector?
    public var isTrue: String?

    public init(visible: Selector? = nil, notVisible: Selector? = nil, isTrue: String? = nil) {
        self.visible = visible
        self.notVisible = notVisible
        self.isTrue = isTrue
    }
}

public enum FlowStepKind: Equatable, Sendable {
    // Standard Maestro steps
    case launchApp(clearState: Bool, arguments: [String], env: [String: String])
    case stopApp(checkLeaks: Bool?)
    case tapOn(selector: Selector, timeout: Double?)
    case doubleTapOn(selector: Selector, timeout: Double?)
    case longPressOn(selector: Selector, timeout: Double?)
    case inputText(String)
    case eraseText(count: Int?)
    case pressKey(key: String, modifiers: [KeyModifier], count: Int)
    case assertVisible(selector: Selector, timeout: Double?)
    case assertNotVisible(selector: Selector, timeout: Double?)
    case extendedWaitUntil(visible: Selector?, notVisible: Selector?, timeout: Double)
    case scroll(direction: ScrollDirection, times: Int, target: Selector?)
    case scrollUntilVisible(element: Selector, direction: ScrollDirection, timeout: Double, maxAttempts: Int)
    case runFlow(file: String?, inlineSteps: [FlowStep]?, env: [String: String])
    case repeatSteps(times: Int?, timesExpression: String? = nil, whileCondition: RepeatWhileCondition?, maxIterations: Int, commands: [FlowStep])
    case takeScreenshot(name: String, window: String?)

    // Reader steps
    case openBook(path: String?, bookId: String? = nil, expectError: Bool = false, timeout: Double?)
    case openURL(url: String, timeout: Double?)
    case linkVault(path: String?)
    case selectQuote(quote: String, prefix: String?, suffix: String?, occurrence: Int?, timeout: Double?)
    case waitForSignal(name: String, timeout: Double?)
    case assertSidecar(SidecarAssertion)
    case assertState(StateAssertion, timeout: Double?)
    case assertSyncServer(SyncServerAssertion, timeout: Double?)
    case assertBookUnchanged
    case editBookFile(operation: EditBookOperation, path: String?)
    case setAppearance(AppearanceMode)
    case recordMetrics(name: String)
    case sampleMemory(label: String?)
    case checkLeaks(allowlistPath: String?)
}

public struct FlowStep: Equatable, Sendable {
    public var index: Int
    public var kind: FlowStepKind
    public var when: FlowCondition?
    public var rawName: String

    public init(index: Int, kind: FlowStepKind, when: FlowCondition? = nil, rawName: String) {
        self.index = index
        self.kind = kind
        self.when = when
        self.rawName = rawName
    }
}

public enum FlowParseError: Error, CustomStringConvertible, Equatable, Sendable {
    case invalidYAML(path: String, detail: String)
    case unknownHeaderKey(path: String, key: String)
    case invalidHeaderValue(path: String, key: String, detail: String)
    case unknownStep(path: String, stepIndex: Int, name: String)
    case unknownStepKey(path: String, stepIndex: Int, step: String, key: String)
    case invalidStep(path: String, stepIndex: Int, step: String, detail: String)
    case missingIncludedFlow(path: String, stepIndex: Int, include: String, resolvedPath: String)
    case cyclicFlowInclude(path: String, include: String)

    public var description: String {
        switch self {
        case .invalidYAML(let path, let detail):
            return "\(path): invalid YAML: \(detail)"
        case .unknownHeaderKey(let path, let key):
            return "\(path): unknown flow header key '\(key)'"
        case .invalidHeaderValue(let path, let key, let detail):
            return "\(path): invalid header value for '\(key)': \(detail)"
        case .unknownStep(let path, let idx, let name):
            return "\(path): step \(idx + 1): unknown step '\(name)'"
        case .unknownStepKey(let path, let idx, let step, let key):
            return "\(path): step \(idx + 1) (\(step)): unknown key '\(key)'"
        case .invalidStep(let path, let idx, let step, let detail):
            return "\(path): step \(idx + 1) (\(step)): \(detail)"
        case .missingIncludedFlow(let path, let idx, let include, let resolvedPath):
            return "\(path): step \(idx + 1) (runFlow): included flow '\(include)' does not exist at \(resolvedPath)"
        case .cyclicFlowInclude(let path, let include):
            return "\(path): cyclic runFlow include '\(include)'"
        }
    }
}
