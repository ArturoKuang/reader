import Foundation

/// Validated 1-based highlight color index (`1...HighlightPalette.count`).
/// Implemented as a struct so the palette can grow without breaking exhaustive switches,
/// while rejecting out-of-range integers at construction boundaries.
public struct HighlightColor: RawRepresentable, Hashable, Codable, Sendable, CaseIterable, Identifiable {
    public let rawValue: Int
    public var id: Int { rawValue }

    public static let yellow = HighlightColor(unchecked: 1)
    public static let green = HighlightColor(unchecked: 2)
    public static let blue = HighlightColor(unchecked: 3)
    public static let pink = HighlightColor(unchecked: 4)
    public static let purple = HighlightColor(unchecked: 5)
    public static let orange = HighlightColor(unchecked: 6)

    public static let allCases: [HighlightColor] = [.yellow, .green, .blue, .pink, .purple, .orange]

    private init(unchecked rawValue: Int) {
        self.rawValue = rawValue
    }

    public init?(rawValue: Int) {
        guard (1...HighlightPalette.count).contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(Int.self)
        guard let color = HighlightColor(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid highlight color index: \(raw)")
        }
        self = color
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func clamping(_ rawValue: Int) -> HighlightColor {
        HighlightColor(rawValue: rawValue) ?? .yellow
    }

    public var hex: String {
        HighlightPalette.hex[rawValue - 1]
    }

    public var name: String {
        HighlightPalette.names[rawValue - 1]
    }

    public var rgb: (r: Double, g: Double, b: Double) {
        let value = Int(hex, radix: 16) ?? 0
        return (
            Double((value >> 16) & 0xff) / 255,
            Double((value >> 8) & 0xff) / 255,
            Double(value & 0xff) / 255
        )
    }
}

public enum HighlightPalette {
    public static let count = SharedTokens.Highlight.hex.count
    /// Unnamed swatches generated from `spec/tokens.json`. Files store colors as 1...6.
    public static let hex = SharedTokens.Highlight.hex
    public static let names = ["Yellow", "Green", "Blue", "Pink", "Purple", "Orange"]

    public static func isValid(_ color: Int) -> Bool {
        HighlightColor(rawValue: color) != nil
    }

    public static func rgb(_ color: Int) -> (r: Double, g: Double, b: Double)? {
        HighlightColor(rawValue: color)?.rgb
    }
}

public enum SidebarMode: String, Codable, Equatable, Sendable, CaseIterable {
    case hidden
    case thumbnails
    case tableOfContents
    case highlightsAndNotes
    case bookmarks
    case marks
    case contactSheet
    case searchResults
}

public enum PanelTab: String, Codable, Equatable, Sendable, CaseIterable {
    case notes
    case words
    case highlights
    case askAI
    case study
}

public enum FitMode: String, Codable, Equatable, Sendable {
    case actual
    case fitWidth
    case fitPage
    case custom
}

public struct Bookmark: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var page: Int?
    public var cfi: String?
    public var title: String
    public var section: String?

    public init(id: String, page: Int? = nil, cfi: String? = nil, title: String, section: String? = nil) {
        self.id = id
        self.page = page
        self.cfi = cfi
        self.title = title
        self.section = section
    }
}

public struct StoredWindowFrame: Codable, Equatable, Sendable {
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
}

public struct ViewState: Codable, Equatable, Sendable {
    public var version: Int
    public var page: Int
    public var scrollY: Double?
    public var zoom: Double
    public var fitMode: FitMode
    /// Preview treats continuous scroll and single/two-page as independent checks.
    public var continuous: Bool
    public var twoPages: Bool
    public var sidebar: SidebarMode
    public var panelVisible: Bool
    public var panelTab: PanelTab
    /// Page number (string key) to clockwise degrees. Applied in memory; the book file is not rewritten.
    public var rotations: [String: Int]
    public var bookmarks: [Bookmark]
    public var lastHighlightColor: Int
    /// Window frame in screen points. Older sidecars omit this.
    public var windowFrame: StoredWindowFrame?
    /// Notes sit beside the page when it has room. Stored as `marginNotes`, because older files say false for every book.
    public var showMarginNotes: Bool
    public var epubTheme: String
    public var epubFont: String
    public var epubLine: Int
    public var epubMargin: Int
    public var epubJustify: Bool
    /// A book outside the vault can point at a book folder. Older sidecars omit this.
    public var vaultBookFolder: String?

    public init(
        version: Int = 1,
        page: Int = 1,
        scrollY: Double? = nil,
        zoom: Double = 1,
        fitMode: FitMode = .fitPage,
        continuous: Bool = true,
        twoPages: Bool = false,
        sidebar: SidebarMode = .thumbnails,
        panelVisible: Bool = true,
        panelTab: PanelTab = .notes,
        rotations: [String: Int] = [:],
        bookmarks: [Bookmark] = [],
        lastHighlightColor: Int = 1,
        windowFrame: StoredWindowFrame? = nil,
        showMarginNotes: Bool = true,
        epubTheme: String = "original",
        epubFont: String = "Original",
        epubLine: Int = 1,
        epubMargin: Int = 1,
        epubJustify: Bool = false,
        vaultBookFolder: String? = nil
    ) {
        self.version = version
        self.page = page
        self.scrollY = scrollY
        self.zoom = zoom
        self.fitMode = fitMode
        self.continuous = continuous
        self.twoPages = twoPages
        self.sidebar = sidebar
        self.panelVisible = panelVisible
        self.panelTab = panelTab
        self.rotations = rotations
        self.bookmarks = bookmarks
        self.lastHighlightColor = lastHighlightColor
        self.windowFrame = windowFrame
        self.showMarginNotes = showMarginNotes
        self.epubTheme = epubTheme
        self.epubFont = epubFont
        self.epubLine = epubLine
        self.epubMargin = epubMargin
        self.epubJustify = epubJustify
        self.vaultBookFolder = vaultBookFolder
    }

    public static var fresh: ViewState { ViewState() }

    private enum CodingKeys: String, CodingKey {
        case version, page, scrollY, zoom, fitMode, continuous, twoPages
        case sidebar, panelVisible, panelTab, rotations, bookmarks, lastHighlightColor, windowFrame
        case showMarginNotes = "marginNotes"
        case epubTheme, epubFont, epubLine, epubMargin, epubJustify, vaultBookFolder
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        page = try container.decodeIfPresent(Int.self, forKey: .page) ?? 1
        scrollY = try container.decodeIfPresent(Double.self, forKey: .scrollY)
        zoom = try container.decodeIfPresent(Double.self, forKey: .zoom) ?? 1
        fitMode = try container.decodeIfPresent(FitMode.self, forKey: .fitMode) ?? .fitPage
        continuous = try container.decodeIfPresent(Bool.self, forKey: .continuous) ?? true
        twoPages = try container.decodeIfPresent(Bool.self, forKey: .twoPages) ?? false
        sidebar = try container.decodeIfPresent(SidebarMode.self, forKey: .sidebar) ?? .thumbnails
        panelVisible = try container.decodeIfPresent(Bool.self, forKey: .panelVisible) ?? true
        panelTab = try container.decodeIfPresent(PanelTab.self, forKey: .panelTab) ?? .notes
        rotations = try container.decodeIfPresent([String: Int].self, forKey: .rotations) ?? [:]
        bookmarks = try container.decodeIfPresent([Bookmark].self, forKey: .bookmarks) ?? []
        lastHighlightColor = try container.decodeIfPresent(Int.self, forKey: .lastHighlightColor) ?? 1
        windowFrame = try container.decodeIfPresent(StoredWindowFrame.self, forKey: .windowFrame)
        showMarginNotes = try container.decodeIfPresent(Bool.self, forKey: .showMarginNotes) ?? true
        epubTheme = try container.decodeIfPresent(String.self, forKey: .epubTheme) ?? "original"
        epubFont = try container.decodeIfPresent(String.self, forKey: .epubFont) ?? "Original"
        epubLine = try container.decodeIfPresent(Int.self, forKey: .epubLine) ?? 1
        epubMargin = try container.decodeIfPresent(Int.self, forKey: .epubMargin) ?? 1
        epubJustify = try container.decodeIfPresent(Bool.self, forKey: .epubJustify) ?? false
        vaultBookFolder = try container.decodeIfPresent(String.self, forKey: .vaultBookFolder)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(page, forKey: .page)
        try container.encodeIfPresent(scrollY, forKey: .scrollY)
        try container.encode(zoom, forKey: .zoom)
        try container.encode(fitMode, forKey: .fitMode)
        try container.encode(continuous, forKey: .continuous)
        try container.encode(twoPages, forKey: .twoPages)
        try container.encode(sidebar, forKey: .sidebar)
        try container.encode(panelVisible, forKey: .panelVisible)
        try container.encode(panelTab, forKey: .panelTab)
        try container.encode(rotations, forKey: .rotations)
        try container.encode(bookmarks, forKey: .bookmarks)
        try container.encode(lastHighlightColor, forKey: .lastHighlightColor)
        try container.encodeIfPresent(windowFrame, forKey: .windowFrame)
        try container.encode(showMarginNotes, forKey: .showMarginNotes)
        try container.encode(epubTheme, forKey: .epubTheme)
        try container.encode(epubFont, forKey: .epubFont)
        try container.encode(epubLine, forKey: .epubLine)
        try container.encode(epubMargin, forKey: .epubMargin)
        try container.encode(epubJustify, forKey: .epubJustify)
        try container.encodeIfPresent(vaultBookFolder, forKey: .vaultBookFolder)
    }
}

/// Exact reading position. `scrollY` is the fraction of the page from the top of the
/// page to the top of the viewport (0 = top). `pdfX`/`pdfY` are PDF user space
/// (origin bottom-left) of that viewport corner when known. EPUB uses `cfi`.
public struct ReadingPosition: Equatable, Sendable {
    public var page: Int?
    public var scrollY: Double?
    public var zoom: Double?
    public var pdfX: Double?
    public var pdfY: Double?
    public var cfi: String?
    public var section: String?
    public var quote: String?
    public var prefix: String?
    public var suffix: String?
    public var annotationID: String?
    /// The quote is where to read on from, so it goes to the top of the view and is not marked.
    public var readsOn = false

    public init(
        page: Int? = nil,
        scrollY: Double? = nil,
        zoom: Double? = nil,
        pdfX: Double? = nil,
        pdfY: Double? = nil,
        cfi: String? = nil,
        section: String? = nil,
        quote: String? = nil,
        prefix: String? = nil,
        suffix: String? = nil,
        annotationID: String? = nil,
        readsOn: Bool = false
    ) {
        self.page = page
        self.scrollY = scrollY
        self.zoom = zoom
        self.pdfX = pdfX
        self.pdfY = pdfY
        self.cfi = cfi
        self.section = section
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.annotationID = annotationID
        self.readsOn = readsOn
    }
}

public struct FrontMatter: Equatable, Sendable {
    public var kind: String
    public var version: Int
    public var document: String
    public var fingerprint: String
    public var pdfID: String?
    public var epubID: String?

    public init(kind: String, version: Int = 1, document: String, fingerprint: String, pdfID: String? = nil, epubID: String? = nil) {
        self.kind = kind
        self.version = version
        self.document = document
        self.fingerprint = fingerprint
        self.pdfID = pdfID
        self.epubID = epubID
    }

    public func withKind(_ kind: String) -> FrontMatter {
        var copy = self
        copy.kind = kind
        return copy
    }

    public var displayTitle: String {
        let file = Paths.stem(document)
        return file.isEmpty ? document : file
    }
}

public struct NoteEntry: Equatable, Sendable, Identifiable {
    public var id: String
    public var page: Int?
    public var cfi: String?
    public var quote: String
    public var prefix: String
    public var suffix: String
    public var section: String?
    public var created: String?
    public var updated: String?
    public var ai: Bool
    public var provider: String?
    public var scope: String
    public var body: String
    public var extras: [String: JSONValue]

    public init(
        id: String,
        page: Int? = nil,
        cfi: String? = nil,
        quote: String,
        prefix: String = "",
        suffix: String = "",
        section: String? = nil,
        created: String? = nil,
        updated: String? = nil,
        ai: Bool = false,
        provider: String? = nil,
        scope: String = "passage",
        body: String,
        extras: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.page = page
        self.cfi = cfi
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.section = section
        self.created = created
        self.updated = updated
        self.ai = ai
        self.provider = provider
        self.scope = scope
        self.body = body
        self.extras = extras
    }
}

public struct HighlightEntry: Equatable, Sendable, Identifiable {
    public var id: String
    public var color: Int
    public var page: Int?
    public var cfi: String?
    public var quote: String
    public var prefix: String
    public var suffix: String
    public var section: String?
    public var rects: [[Double]]
    public var noteID: String?
    public var extras: [String: JSONValue]

    public init(
        id: String,
        color: Int,
        page: Int? = nil,
        cfi: String? = nil,
        quote: String,
        prefix: String = "",
        suffix: String = "",
        section: String? = nil,
        rects: [[Double]] = [],
        noteID: String? = nil,
        extras: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.color = color
        self.page = page
        self.cfi = cfi
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.section = section
        self.rects = rects
        self.noteID = noteID
        self.extras = extras
    }
}

public struct LookupEntry: Equatable, Sendable, Identifiable {
    public var id: String
    public var page: Int?
    public var cfi: String?
    public var section: String?
    public var quote: String
    public var prefix: String
    public var suffix: String
    public var sentence: String
    public var date: String
    public var extras: [String: JSONValue]

    public init(
        id: String,
        page: Int? = nil,
        cfi: String? = nil,
        section: String? = nil,
        quote: String,
        prefix: String = "",
        suffix: String = "",
        sentence: String,
        date: String,
        extras: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.page = page
        self.cfi = cfi
        self.section = section
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.sentence = sentence
        self.date = date
        self.extras = extras
    }
}

public struct WordEntry: Equatable, Sendable, Identifiable {
    public var id: String
    public var word: String
    public var definition: String
    public var explanation: String?
    public var explanationProvider: String?
    public var pronunciation: String?
    public var partOfSpeech: String?
    public var learned: Bool
    public var lookups: [LookupEntry]
    public var extras: [String: JSONValue]

    public var count: Int { lookups.count }

    public init(
        id: String,
        word: String,
        definition: String,
        explanation: String? = nil,
        explanationProvider: String? = nil,
        pronunciation: String? = nil,
        partOfSpeech: String? = nil,
        learned: Bool = false,
        lookups: [LookupEntry] = [],
        extras: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.word = word
        self.definition = definition
        self.explanation = explanation
        self.explanationProvider = explanationProvider
        self.pronunciation = pronunciation
        self.partOfSpeech = partOfSpeech
        self.learned = learned
        self.lookups = lookups
        self.extras = extras
    }
}

public enum MarkScope: String, Equatable, Sendable {
    case local
    case global

    /// Uppercase letters are global across books (vim file marks). Everything else
    /// that can be a mark — lowercase, digits, punctuation — stays in the book.
    public static func forSymbol(_ symbol: String) -> MarkScope {
        guard symbol.count == 1, let character = symbol.first else { return .local }
        if character.isLetter && character.isUppercase { return .global }
        return .local
    }
}

public struct MarkEntry: Equatable, Sendable, Identifiable {
    public var id: String
    public var symbol: String
    public var scope: MarkScope
    public var position: ReadingPosition
    public var bookFingerprint: String?
    public var bookPath: String?
    public var documentTitle: String?
    public var setAt: String
    public var extras: [String: JSONValue]

    public init(
        id: String,
        symbol: String,
        scope: MarkScope? = nil,
        position: ReadingPosition,
        bookFingerprint: String? = nil,
        bookPath: String? = nil,
        documentTitle: String? = nil,
        setAt: String,
        extras: [String: JSONValue] = [:]
    ) {
        self.id = id
        self.symbol = symbol
        self.scope = scope ?? MarkScope.forSymbol(symbol)
        self.position = position
        self.bookFingerprint = bookFingerprint
        self.bookPath = bookPath
        self.documentTitle = documentTitle
        self.setAt = setAt
        self.extras = extras
    }
}

public enum ProviderID: String, Codable, Equatable, Sendable, CaseIterable {
    case agyCLI
    case claudeCLI
    case codexCLI
    case openai
    case anthropic

    public var label: String {
        switch self {
        case .agyCLI: return "Agy"
        case .claudeCLI: return "Claude Code"
        case .codexCLI: return "Codex"
        case .openai: return "ChatGPT"
        case .anthropic: return "Claude"
        }
    }

    public var isCLI: Bool {
        self == .agyCLI || self == .claudeCLI || self == .codexCLI
    }
}

public enum AgyDefaults {
    public static let defaultModel = "gemini-4-neon"
}

public enum PacerDefaults {
    public static let defaultWPM = 320
    public static let defaultRampTargetWPM = 450
}

public struct AISettings: Codable, Equatable, Sendable {
    public var defaultProvider: ProviderID
    public var openAIModel: String
    public var anthropicModel: String
    public var agyModel: String
    public var openAIContextTokens: Int
    public var anthropicContextTokens: Int
    public var agyCLIPath: String?
    public var claudeCLIPath: String?
    public var codexCLIPath: String?
    public var fastLookupEnabled: Bool
    public var lookupUsesDefault: Bool
    public var lookupProvider: ProviderID
    /// Suggested notes stay off until the reader turns them on.
    public var suggestedNotes: Bool
    /// The small bar above a text selection. Preview-style reading can turn it off.
    public var showSelectionBar: Bool
    /// Read-aloud speed; 1.0 is the normal speaking rate.
    public var ttsRateMultiplier: Double
    /// nil uses the default Kokoro voice.
    public var ttsVoiceIdentifier: String?
    /// Prefer a sibling audiobook file over synthesized TTS when one is available.
    public var ttsPreferAudiobook: Bool
    /// Dims the page outside the active sentence while Read Aloud is active.
    public var ttsSpotlightEnabled: Bool
    /// Gradually nudges Read Aloud speed up during continuous listening.
    public var ttsRampEnabled: Bool
    /// Target rate ceiling for Read Aloud gradual speed ramping.
    public var ttsRampTargetRate: Double
    /// Base speed in words per minute for Silent Visual Pacer.
    public var pacerWPM: Int
    /// Dims the page outside the active sentence while Silent Visual Pacer is active.
    public var pacerSpotlightEnabled: Bool
    /// Gradually nudges Silent Visual Pacer WPM upward during continuous reading.
    public var pacerRampEnabled: Bool
    /// Target WPM ceiling for Silent Visual Pacer speed ramping.
    public var pacerRampTargetWPM: Int

    public init(
        defaultProvider: ProviderID = .agyCLI,
        openAIModel: String = "gpt-4.1",
        anthropicModel: String = "claude-sonnet-4-5",
        agyModel: String = AgyDefaults.defaultModel,
        openAIContextTokens: Int = 1_047_576,
        anthropicContextTokens: Int = 200_000,
        agyCLIPath: String? = nil,
        claudeCLIPath: String? = nil,
        codexCLIPath: String? = nil,
        fastLookupEnabled: Bool = true,
        lookupUsesDefault: Bool = true,
        lookupProvider: ProviderID = .agyCLI,
        suggestedNotes: Bool = false,
        showSelectionBar: Bool = true,
        ttsRateMultiplier: Double = 1.0,
        ttsVoiceIdentifier: String? = nil,
        ttsPreferAudiobook: Bool = true,
        ttsSpotlightEnabled: Bool = false,
        ttsRampEnabled: Bool = false,
        ttsRampTargetRate: Double = 1.5,
        pacerWPM: Int = PacerDefaults.defaultWPM,
        pacerSpotlightEnabled: Bool = true,
        pacerRampEnabled: Bool = false,
        pacerRampTargetWPM: Int = PacerDefaults.defaultRampTargetWPM
    ) {
        self.defaultProvider = defaultProvider
        self.openAIModel = openAIModel
        self.anthropicModel = anthropicModel
        self.agyModel = agyModel
        self.openAIContextTokens = openAIContextTokens
        self.anthropicContextTokens = anthropicContextTokens
        self.agyCLIPath = agyCLIPath
        self.claudeCLIPath = claudeCLIPath
        self.codexCLIPath = codexCLIPath
        self.fastLookupEnabled = fastLookupEnabled
        self.lookupUsesDefault = lookupUsesDefault
        self.lookupProvider = lookupProvider
        self.suggestedNotes = suggestedNotes
        self.showSelectionBar = showSelectionBar
        self.ttsRateMultiplier = ttsRateMultiplier
        self.ttsVoiceIdentifier = ttsVoiceIdentifier
        self.ttsPreferAudiobook = ttsPreferAudiobook
        self.ttsSpotlightEnabled = ttsSpotlightEnabled
        self.ttsRampEnabled = ttsRampEnabled
        self.ttsRampTargetRate = ttsRampTargetRate
        self.pacerWPM = pacerWPM
        self.pacerSpotlightEnabled = pacerSpotlightEnabled
        self.pacerRampEnabled = pacerRampEnabled
        self.pacerRampTargetWPM = pacerRampTargetWPM
    }

    private enum CodingKeys: String, CodingKey {
        case defaultProvider, openAIModel, anthropicModel, agyModel, openAIContextTokens, anthropicContextTokens
        case agyCLIPath, claudeCLIPath, codexCLIPath, fastLookupEnabled
        case lookupUsesDefault, lookupProvider, suggestedNotes, showSelectionBar
        case ttsRateMultiplier, ttsVoiceIdentifier, ttsPreferAudiobook
        case ttsSpotlightEnabled, ttsRampEnabled, ttsRampTargetRate
        case pacerWPM, pacerSpotlightEnabled, pacerRampEnabled, pacerRampTargetWPM
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let rawDefault = try container.decodeIfPresent(String.self, forKey: .defaultProvider) {
            defaultProvider = ProviderID(rawValue: rawDefault) ?? .agyCLI
        } else {
            defaultProvider = .agyCLI
        }
        openAIModel = try container.decodeIfPresent(String.self, forKey: .openAIModel) ?? "gpt-4.1"
        anthropicModel = try container.decodeIfPresent(String.self, forKey: .anthropicModel) ?? "claude-sonnet-4-5"
        agyModel = try container.decodeIfPresent(String.self, forKey: .agyModel) ?? AgyDefaults.defaultModel
        openAIContextTokens = try container.decodeIfPresent(Int.self, forKey: .openAIContextTokens) ?? 1_047_576
        anthropicContextTokens = try container.decodeIfPresent(Int.self, forKey: .anthropicContextTokens) ?? 200_000
        agyCLIPath = try container.decodeIfPresent(String.self, forKey: .agyCLIPath)
        claudeCLIPath = try container.decodeIfPresent(String.self, forKey: .claudeCLIPath)
        codexCLIPath = try container.decodeIfPresent(String.self, forKey: .codexCLIPath)
        fastLookupEnabled = try container.decodeIfPresent(Bool.self, forKey: .fastLookupEnabled) ?? true
        lookupUsesDefault = try container.decodeIfPresent(Bool.self, forKey: .lookupUsesDefault) ?? true
        if let rawLookup = try container.decodeIfPresent(String.self, forKey: .lookupProvider) {
            lookupProvider = ProviderID(rawValue: rawLookup) ?? .agyCLI
        } else {
            lookupProvider = .agyCLI
        }
        suggestedNotes = try container.decodeIfPresent(Bool.self, forKey: .suggestedNotes) ?? false
        showSelectionBar = try container.decodeIfPresent(Bool.self, forKey: .showSelectionBar) ?? true
        ttsRateMultiplier = try container.decodeIfPresent(Double.self, forKey: .ttsRateMultiplier) ?? 1.0
        ttsVoiceIdentifier = try container.decodeIfPresent(String.self, forKey: .ttsVoiceIdentifier)
        ttsPreferAudiobook = try container.decodeIfPresent(Bool.self, forKey: .ttsPreferAudiobook) ?? true
        ttsSpotlightEnabled = try container.decodeIfPresent(Bool.self, forKey: .ttsSpotlightEnabled) ?? false
        ttsRampEnabled = try container.decodeIfPresent(Bool.self, forKey: .ttsRampEnabled) ?? false
        ttsRampTargetRate = try container.decodeIfPresent(Double.self, forKey: .ttsRampTargetRate) ?? 1.5
        pacerWPM = try container.decodeIfPresent(Int.self, forKey: .pacerWPM) ?? PacerDefaults.defaultWPM
        pacerSpotlightEnabled = try container.decodeIfPresent(Bool.self, forKey: .pacerSpotlightEnabled) ?? true
        pacerRampEnabled = try container.decodeIfPresent(Bool.self, forKey: .pacerRampEnabled) ?? false
        pacerRampTargetWPM = try container.decodeIfPresent(Int.self, forKey: .pacerRampTargetWPM) ?? PacerDefaults.defaultRampTargetWPM
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(defaultProvider, forKey: .defaultProvider)
        try container.encode(openAIModel, forKey: .openAIModel)
        try container.encode(anthropicModel, forKey: .anthropicModel)
        try container.encode(agyModel, forKey: .agyModel)
        try container.encode(openAIContextTokens, forKey: .openAIContextTokens)
        try container.encode(anthropicContextTokens, forKey: .anthropicContextTokens)
        try container.encodeIfPresent(agyCLIPath, forKey: .agyCLIPath)
        try container.encodeIfPresent(claudeCLIPath, forKey: .claudeCLIPath)
        try container.encodeIfPresent(codexCLIPath, forKey: .codexCLIPath)
        try container.encode(fastLookupEnabled, forKey: .fastLookupEnabled)
        try container.encode(lookupUsesDefault, forKey: .lookupUsesDefault)
        try container.encode(lookupProvider, forKey: .lookupProvider)
        try container.encode(suggestedNotes, forKey: .suggestedNotes)
        try container.encode(showSelectionBar, forKey: .showSelectionBar)
        try container.encode(ttsRateMultiplier, forKey: .ttsRateMultiplier)
        try container.encodeIfPresent(ttsVoiceIdentifier, forKey: .ttsVoiceIdentifier)
        try container.encode(ttsPreferAudiobook, forKey: .ttsPreferAudiobook)
        try container.encode(ttsSpotlightEnabled, forKey: .ttsSpotlightEnabled)
        try container.encode(ttsRampEnabled, forKey: .ttsRampEnabled)
        try container.encode(ttsRampTargetRate, forKey: .ttsRampTargetRate)
        try container.encode(pacerWPM, forKey: .pacerWPM)
        try container.encode(pacerSpotlightEnabled, forKey: .pacerSpotlightEnabled)
        try container.encode(pacerRampEnabled, forKey: .pacerRampEnabled)
        try container.encode(pacerRampTargetWPM, forKey: .pacerRampTargetWPM)
    }

    public static let `default` = AISettings()

    public func contextTokens(for provider: ProviderID) -> Int {
        switch provider {
        case .openai: return openAIContextTokens
        case .anthropic: return anthropicContextTokens
        case .agyCLI, .claudeCLI, .codexCLI: return Int.max
        }
    }

    public func model(for provider: ProviderID) -> String? {
        switch provider {
        case .openai: return openAIModel
        case .anthropic: return anthropicModel
        case .agyCLI: return agyModel.isEmpty ? nil : agyModel
        case .claudeCLI, .codexCLI: return nil
        }
    }
}
