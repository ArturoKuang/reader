import Foundation

/// An exact spot in a document's text: a 0-based page or section, and a UTF-16
/// offset into the page or section text the planner was given.
public struct TTSTextPosition: Equatable, Sendable {
    public var pageOrSection: Int
    public var utf16Offset: Int

    public init(pageOrSection: Int, utf16Offset: Int) {
        self.pageOrSection = pageOrSection
        self.utf16Offset = utf16Offset
    }
}

/// The words to search for when a spot has no usable position.
public struct TTSQuoteAnchor: Equatable, Sendable {
    public var text: String
    public var prefix: String
    public var suffix: String
    /// The 0-based locator index preferred among repeated matches.
    public var pageOrSection: Int?

    public init(text: String, prefix: String = "", suffix: String = "", pageOrSection: Int? = nil) {
        self.text = text
        self.prefix = prefix
        self.suffix = suffix
        self.pageOrSection = pageOrSection
    }
}

/// Where playback should begin.
public enum TTSStartAnchor: Equatable, Sendable {
    case viewport
    /// A spot the reader pointed at or selected. A nil `utf16Offset` means the
    /// document could not say where it is, so only `fallback` is left.
    case position(pageOrSection: Int, utf16Offset: Int?, fallback: TTSQuoteAnchor?)
    /// A phrase with no known position.
    case quote(TTSQuoteAnchor)
    case location(chapterIndex: Int, segmentIndex: Int, utf16Offset: Int)
}

/// A start anchor mapped onto the chapter plans.
public struct TTSStartResolution: Equatable, Sendable {
    public var target: TTSSeekTarget
    /// The target may not be the spot that was asked for, so the reader should be told.
    public var isApproximate: Bool

    public init(target: TTSSeekTarget, isApproximate: Bool) {
        self.target = target
        self.isApproximate = isApproximate
    }
}

public enum TTSStartResolver {
    /// Nil means start from the viewport: either it was asked for, or nothing matched.
    public static func resolve(_ anchor: TTSStartAnchor, in chapters: [TTSChapterPlan]) -> TTSStartResolution? {
        switch anchor {
        case .viewport:
            return nil
        case .location(let chapter, let segment, let offset):
            let target = TTSSeekTarget(chapterIndex: chapter, segmentIndex: segment, charOffset: offset)
            return TTSStartResolution(target: target, isApproximate: false)
        case .position(let pageOrSection, let offset, let fallback):
            if let offset, let target = target(pageOrSection: pageOrSection, utf16Offset: offset, in: chapters) {
                return TTSStartResolution(target: target, isApproximate: false)
            }
            // Even a whole-quote match may be a different repeat of the words.
            guard let fallback, let match = match(fallback, in: chapters) else { return nil }
            return TTSStartResolution(target: match.target, isApproximate: true)
        case .quote(let quote):
            guard let match = match(quote, in: chapters) else { return nil }
            return TTSStartResolution(target: match.target, isApproximate: match.kind != .exact)
        }
    }

    /// The first segment on the page or section that ends after the offset, starting
    /// at the word that holds the offset, or at the next word when it falls between two.
    /// Nil when the page or section has no text after the offset.
    public static func target(pageOrSection: Int, utf16Offset: Int, in chapters: [TTSChapterPlan]) -> TTSSeekTarget? {
        let offset = max(utf16Offset, 0)
        for (chapterIndex, chapter) in chapters.enumerated() {
            for (segmentIndex, segment) in chapter.segments.enumerated() {
                let source = segment.locator.sourceRange
                guard segment.locator.pageOrSectionIndex == pageOrSection, source.end > offset else { continue }
                let local = offset - source.location
                // Past the last word there is only punctuation, which belongs to that word.
                let word = segment.wordRanges.firstIndex { $0.end > local } ?? segment.wordRanges.indices.last
                // Leading punctuation belongs to the first word, so it starts at 0.
                let start = word.map { $0 == 0 || local <= 0 ? 0 : segment.wordRanges[$0].location } ?? 0
                return TTSSeekTarget(chapterIndex: chapterIndex, segmentIndex: segmentIndex, charOffset: start)
            }
        }
        return nil
    }

    /// `location` if the page text there reads like the start of `selected`, ignoring
    /// whitespace. A document view's character indexes are not trusted without this.
    public static func verifiedOffset(_ location: Int, of selected: String, in pageText: String) -> Int? {
        func isSpace(_ unit: UInt16) -> Bool {
            Unicode.Scalar(unit)?.properties.isWhitespace ?? false
        }
        let page = pageText.utf16
        guard location >= 0, location < page.count else { return nil }
        let head = Array(selected.utf16.lazy.filter { !isSpace($0) }.prefix(24))
        guard !head.isEmpty else { return nil }
        let found = page.dropFirst(location).lazy.filter { !isSpace($0) }.prefix(head.count)
        return found.elementsEqual(head) ? location : nil
    }

    private static func match(_ quote: TTSQuoteAnchor, in chapters: [TTSChapterPlan]) -> TTSStartMatch? {
        TTSTextPlanner.findStartSegment(
            matchingQuote: quote.text, prefix: quote.prefix, suffix: quote.suffix,
            preferredPageOrSection: quote.pageOrSection, in: chapters
        )
    }
}

/// What a "read from here" request pointed at, so the toggle can tell
/// "stop reading" from "read from over there instead".
public struct TTSStartKey: Equatable, Sendable {
    public var pane: ObjectIdentifier
    public var position: TTSTextPosition?
    public var text: String

    public init(pane: ObjectIdentifier, position: TTSTextPosition?, text: String) {
        self.pane = pane
        self.position = position
        self.text = text
    }

    /// The same pane and the same page, section, and offset. Words only decide
    /// when neither request has a position.
    public func isSameSpot(as other: TTSStartKey) -> Bool {
        guard pane == other.pane else { return false }
        if position == nil, other.position == nil { return text == other.text }
        return position == other.position
    }

    /// Whether the Read Aloud toggle closes the player. With nothing selected it
    /// always does; a selection closes it only when playback started right there.
    public static func toggleStops(isActive: Bool, selected: TTSStartKey?, started: TTSStartKey?) -> Bool {
        guard isActive else { return false }
        guard let selected else { return true }
        return started.map(selected.isSameSpot) ?? false
    }
}
