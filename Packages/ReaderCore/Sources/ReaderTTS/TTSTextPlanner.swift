import Foundation
import ReaderModels
import ReaderFormats

/// A resolved "read from here" request.
public struct TTSStartMatch: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The whole quote was found.
        case exact
        /// Only the opening words of the quote were found.
        case partial
        /// Nothing matched; this is the start of the preferred page or section.
        case pageOrSection
    }
    public var target: TTSSeekTarget
    public var kind: Kind
}

public enum TTSTextPlanner {
    public static let defaultMaxUTF16Length = 360

    /// Geometry and source UTF-16 ranges of one visual line in a PDF page's top or bottom margin.
    public struct PageLine: Equatable, Sendable {
        /// UTF-16 ranges inside `PageSource.text` that make up this visual line.
        public var utf16Ranges: [TTSUTF16Range]
        /// Visual top of the line as a fraction of visual page height (`0` = top edge, `1` = bottom edge).
        public var normalizedMinY: Double
        /// Visual bottom of the line as a fraction of visual page height (`0` = top edge, `1` = bottom edge).
        public var normalizedMaxY: Double
        /// Visual line height as a fraction of visual page height.
        public var normalizedHeight: Double
        /// Text of the visual line.
        public var text: String

        public var normalizedMidY: Double { (normalizedMinY + normalizedMaxY) * 0.5 }

        public init(
            utf16Ranges: [TTSUTF16Range],
            normalizedMinY: Double,
            normalizedMaxY: Double,
            normalizedHeight: Double,
            text: String
        ) {
            self.utf16Ranges = utf16Ranges
            self.normalizedMinY = normalizedMinY
            self.normalizedMaxY = normalizedMaxY
            self.normalizedHeight = normalizedHeight
            self.text = text
        }
    }

    public struct PageSource: Equatable, Sendable {
        public var pageIndex: Int
        public var text: String
        /// Optional visual lines from the top and bottom margin bands of the page, used
        /// to skip running headers, footers, and page numbers without shifting UTF-16 locators.
        public var marginLines: [PageLine]

        public init(pageIndex: Int, text: String, marginLines: [PageLine] = []) {
            self.pageIndex = pageIndex
            self.text = text
            self.marginLines = marginLines
        }
    }

    public struct OutlineBound: Equatable, Sendable {
        public var title: String
        public var startPageIndex: Int

        public init(title: String, startPageIndex: Int) {
            self.title = title
            self.startPageIndex = startPageIndex
        }
    }

    public struct WebSectionSource: Equatable, Sendable {
        public var sectionIndex: Int
        public var title: String
        public var text: String

        public init(sectionIndex: Int, title: String, text: String) {
            self.sectionIndex = sectionIndex
            self.title = title
            self.text = text
        }
    }

    public enum LineBreaks: Sendable {
        /// Every newline ends a sentence (block-structured text).
        case boundary
        /// Single newlines are layout wraps; only blank lines end a sentence (PDF).
        case soft
    }

    public typealias Segment = (range: TTSUTF16Range, text: String, words: [TTSUTF16Range])

    // MARK: - Chapter builders

    /// Chapters follow the outline; pages before the first entry form their own
    /// chapter. Without a usable outline, pages are grouped in fixed chunks.
    /// Chapters with no speakable text are omitted.
    public static func planPDF(
        pages: [PageSource],
        outline: [OutlineBound],
        bookTitles: [String] = [],
        fallbackChunkSize: Int = 10
    ) -> [TTSChapterPlan] {
        let ordered = pages.sorted { $0.pageIndex < $1.pageIndex }
        guard let lastPage = ordered.last?.pageIndex else { return [] }
        let excludedByPage = TTSPDFChromeFilter.excludedRanges(in: ordered, outline: outline, bookTitles: bookTitles)

        var bounds: [OutlineBound] = []
        let sorted = outline.enumerated()
            .filter { (0...lastPage).contains($0.element.startPageIndex) }
            .sorted { ($0.element.startPageIndex, $0.offset) < ($1.element.startPageIndex, $1.offset) }
        for (_, bound) in sorted {
            // The innermost (last listed) heading names a page that several share.
            if bounds.last?.startPageIndex == bound.startPageIndex { bounds.removeLast() }
            bounds.append(bound)
        }

        var groups: [(title: String, pages: [PageSource])] = []
        if bounds.isEmpty {
            let size = max(fallbackChunkSize, 1)
            for start in stride(from: 0, to: ordered.count, by: size) {
                let chunk = Array(ordered[start..<min(start + size, ordered.count)])
                groups.append((pageTitle(chunk), chunk))
            }
        } else {
            let front = ordered.filter { $0.pageIndex < bounds[0].startPageIndex }
            if !front.isEmpty { groups.append((pageTitle(front), front)) }
            for (index, bound) in bounds.enumerated() {
                let end = index + 1 < bounds.count ? bounds[index + 1].startPageIndex : Int.max
                let members = ordered.filter { $0.pageIndex >= bound.startPageIndex && $0.pageIndex < end }
                groups.append((bound.title, members))
            }
        }

        return plans(groups.map { group in
            var drafts: [TTSDocumentSegment] = []
            var sentenceBase = 0
            for page in group.pages {
                let slices = keptSlices(of: page.text, excluding: excludedByPage[page.pageIndex] ?? [])
                for slice in slices {
                    let pieces = split(slice.text, maxUTF16Length: defaultMaxUTF16Length, lineBreaks: .soft)
                    for piece in pieces {
                        let wrapHyphens = TTSSpeechTextSanitizer.pdfLineBreakHyphenOffsets(in: piece.text)
                        // Same UTF-16 length, so offsets into the page stay valid.
                        let spoken = String(String.UnicodeScalarView(piece.text.unicodeScalars.map {
                            CharacterSet.newlines.contains($0) ? " " : $0
                        }))
                        let pageRange = TTSUTF16Range(
                            location: slice.utf16Offset + piece.range.location,
                            length: piece.range.length
                        )
                        drafts.append(TTSDocumentSegment(
                            sentenceIndex: sentenceBase + piece.sentence,
                            text: spoken,
                            wordRanges: piece.words,
                            locator: .pdf(pageIndex: page.pageIndex, utf16Range: pageRange),
                            lineBreakHyphenOffsets: wrapHyphens
                        ))
                    }
                    sentenceBase += (pieces.last?.sentence).map { $0 + 1 } ?? 0
                }
            }
            return (group.title, drafts)
        })
    }

    /// Splits `text` into contiguous non-excluded slices while keeping each slice's
    /// exact UTF-16 start offset in `text`.
    private static func keptSlices(of text: String, excluding excluded: [TTSUTF16Range]) -> [(utf16Offset: Int, text: String)] {
        guard !excluded.isEmpty else { return [(0, text)] }
        let nsText = text as NSString
        let total = nsText.length
        guard total > 0 else { return [] }
        var slices: [(utf16Offset: Int, text: String)] = []
        var cursor = 0
        for range in excluded {
            let start = min(max(range.location, cursor), total)
            let end = min(max(range.end, start), total)
            if start > cursor {
                slices.append((cursor, nsText.substring(with: NSRange(location: cursor, length: start - cursor))))
            }
            cursor = max(cursor, end)
        }
        if cursor < total {
            slices.append((cursor, nsText.substring(with: NSRange(location: cursor, length: total - cursor))))
        }
        return slices
    }

    /// One chapter per section that has speakable text.
    public static func planWeb(sections: [WebSectionSource], lineBreaks: LineBreaks = .boundary) -> [TTSChapterPlan] {
        plans(sections.map { section in
            let drafts = split(section.text, maxUTF16Length: defaultMaxUTF16Length, lineBreaks: lineBreaks).map { piece in
                TTSDocumentSegment(
                    sentenceIndex: piece.sentence,
                    text: piece.text,
                    wordRanges: piece.words,
                    locator: .web(sectionIndex: section.sectionIndex, textOffset: piece.range.location, textLength: piece.range.length)
                )
            }
            return (section.title, drafts)
        })
    }

    /// One chapter per spine item with text; the section index is the spine
    /// index. Offsets refer to the extracted plain text, not the live DOM; use
    /// `planWeb` with DOM text when highlighting.
    public static func planEPUB(_ book: EPUBBook) -> [TTSChapterPlan] {
        let placements = SpineChapters.placements(spine: book.spine, toc: book.toc)
        return planWeb(sections: book.spine.enumerated().map { index, item in
            let title = placements[index].title
            return WebSectionSource(
                sectionIndex: index,
                title: title.isEmpty ? "Section \(index + 1)" : title,
                text: book.xhtml(for: item.href).map(epubText) ?? ""
            )
        })
    }

    /// One chapter per heading section; frontmatter is never part of a section.
    /// Offsets refer to `MarkdownSection.plainText`, not the live DOM.
    public static func planMarkdown(_ model: MarkdownDocumentModel) -> [TTSChapterPlan] {
        planWeb(sections: model.sections.map {
            WebSectionSource(sectionIndex: $0.index, title: $0.title.isEmpty ? model.title : $0.title, text: $0.plainText)
        })
    }

    private static func epubText(_ xhtml: String) -> String {
        let body = xhtml.range(of: "<body", options: .caseInsensitive).map { String(xhtml[$0.lowerBound...]) } ?? xhtml
        // Source wrapping is not a sentence break; block tags add real ones.
        return XHTMLText.plain(body.components(separatedBy: .newlines).joined(separator: " "))
    }

    private static func pageTitle(_ pages: [PageSource]) -> String {
        guard let first = pages.first?.pageIndex, let last = pages.last?.pageIndex else { return "" }
        return first == last ? "Page \(first + 1)" : "Pages \(first + 1)–\(last + 1)"
    }

    private static func plans(_ chapters: [(title: String, segments: [TTSDocumentSegment])]) -> [TTSChapterPlan] {
        let speakable = chapters.filter { !$0.segments.isEmpty }
        return speakable.enumerated().map { index, chapter in
            TTSChapterPlan(chapterIndex: index, title: chapter.title, totalChapters: speakable.count, segments: chapter.segments)
        }
    }

    // MARK: - Segmentation

    /// Sentences (and clauses of over-long sentences) as verbatim slices of
    /// `text`. Word ranges are relative to each slice.
    public static func segmentText(
        _ text: String,
        maxUTF16Length: Int = defaultMaxUTF16Length,
        lineBreaks: LineBreaks = .boundary
    ) -> [Segment] {
        split(text, maxUTF16Length: maxUTF16Length, lineBreaks: lineBreaks).map { ($0.range, $0.text, $0.words) }
    }

    public static func wordRanges(in text: String) -> [TTSUTF16Range] {
        var ranges: [TTSUTF16Range] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            ranges.append(TTSUTF16Range(NSRange(range, in: text)))
        }
        return ranges
    }

    private struct Piece {
        var range: TTSUTF16Range
        var text: String
        var words: [TTSUTF16Range]
        var sentence: Int
    }

    private static func split(_ text: String, maxUTF16Length: Int, lineBreaks: LineBreaks) -> [Piece] {
        // Working in graphemes means no cut can divide a surrogate pair or cluster.
        let characters = Array(text)
        var offsets = [0]
        offsets.reserveCapacity(characters.count + 1)
        for character in characters { offsets.append(offsets[offsets.count - 1] + character.utf16.count) }

        var pieces: [Piece] = []
        var sentence = 0
        for bounds in sentenceBounds(characters, lineBreaks: lineBreaks) {
            var produced = false
            for clause in clauses(characters, offsets: offsets, in: bounds, limit: max(maxUTF16Length, 1)) {
                let slice = String(characters[clause])
                guard slice.contains(where: { $0.isLetter || $0.isNumber || $0.unicodeScalars.first?.properties.isEmojiPresentation == true }) else { continue }
                let range = TTSUTF16Range(location: offsets[clause.lowerBound], length: offsets[clause.upperBound] - offsets[clause.lowerBound])
                pieces.append(Piece(range: range, text: slice, words: wordRanges(in: slice), sentence: sentence))
                produced = true
            }
            if produced { sentence += 1 }
        }
        return pieces
    }

    static let latinTerminators: Set<Character> = [".", "!", "?", "…", "؟", "।"]
    static let wideTerminators: Set<Character> = ["。", "！", "？", "｡"]
    static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "}", "»", "」", "』", "）"]

    private static func sentenceBounds(_ c: [Character], lineBreaks: LineBreaks) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0

        func close(_ end: Int) {
            var low = start
            var high = end
            while low < high, c[low].isWhitespace { low += 1 }
            while high > low, c[high - 1].isWhitespace { high -= 1 }
            if low < high { result.append(low..<high) }
            start = end
        }

        var index = 0
        while index < c.count {
            let character = c[index]
            if character.isNewline {
                var next = index + 1
                while next < c.count, c[next].isWhitespace, !c[next].isNewline { next += 1 }
                if lineBreaks == .boundary || (next < c.count && c[next].isNewline) { close(index) }
                index += 1
                continue
            }
            guard latinTerminators.contains(character) || wideTerminators.contains(character) else {
                index += 1
                continue
            }
            var end = index + 1
            var wide = wideTerminators.contains(character)
            while end < c.count, latinTerminators.contains(c[end]) || wideTerminators.contains(c[end]) || closers.contains(c[end]) {
                if wideTerminators.contains(c[end]) { wide = true }
                end += 1
            }
            if wide || end == c.count || (c[end].isWhitespace && endsSentence(c, terminator: index, after: end, start: start)) {
                close(end)
            }
            index = end
        }
        close(c.count)
        return result
    }

    /// Abbreviations that never end a sentence.
    private static let boundAbbreviations: Set<String> = [
        "dr", "mr", "mrs", "ms", "prof", "sr", "jr", "st", "mt", "gen", "rev", "vs", "e.g", "i.e", "cf",
        "fig", "figs", "eq", "eqs", "vol", "pp", "ch", "sec", "approx",
    ]
    /// Abbreviations that end a sentence only before a typical sentence opener.
    private static let looseAbbreviations: Set<String> = ["etc", "al", "u.s", "u.k", "e.u", "a.m", "p.m", "inc", "ltd", "co"]
    private static let sentenceOpeners: Set<String> = [
        "The", "This", "That", "These", "Those", "It", "He", "She", "They", "We", "You", "I", "In", "On", "At",
        "But", "And", "However", "There", "Then", "When", "If", "Our", "Their", "His", "Her", "Its",
    ]

    private static func endsSentence(_ c: [Character], terminator: Int, after end: Int, start: Int) -> Bool {
        var next = end
        while next < c.count, c[next].isWhitespace { next += 1 }
        guard next < c.count else { return true }
        // "approx. five", or `"Why?" she asked`.
        if c[next].isLowercase { return false }
        guard c[terminator] == ".", end == terminator + 1 || closers.contains(c[terminator + 1]) else { return true }

        var begin = terminator
        while begin > start, c[begin - 1].isLetter || c[begin - 1].isNumber || c[begin - 1] == "." { begin -= 1 }
        let token = String(c[begin..<terminator])
        let lower = token.lowercased()
        if boundAbbreviations.contains(lower) { return false }
        if lower == "no" { return !c[next].isNumber }
        if looseAbbreviations.contains(lower) {
            var wordEnd = next
            while wordEnd < c.count, c[wordEnd].isLetter { wordEnd += 1 }
            return sentenceOpeners.contains(String(c[next..<wordEnd]))
        }
        // Initials such as "J. K. Rowling".
        if token.count == 1, let only = token.first, only.isUppercase, only != "I" { return false }
        // A list number opening the sentence: "1. Introduction".
        if !token.isEmpty, token.count <= 3, token.allSatisfy(\.isNumber),
           c[start..<begin].allSatisfy(\.isWhitespace) { return false }
        return true
    }

    private static let strongClauseMarks: Set<Character> = [";", ":", "—", "；", "："]
    private static let weakClauseMarks: Set<Character> = [",", "，", "、"]

    /// Cuts a sentence longer than `limit` UTF-16 units, preferring clause marks,
    /// then spaces, then any grapheme boundary.
    private static func clauses(_ c: [Character], offsets: [Int], in sentence: Range<Int>, limit: Int) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = sentence.lowerBound
        while offsets[sentence.upperBound] - offsets[start] > limit {
            var strong: Int?
            var weak: Int?
            var space: Int?
            var hard = start + 1
            var index = start
            while index < sentence.upperBound, offsets[index + 1] - offsets[start] <= limit {
                let character = c[index]
                let cut = index + 1
                hard = cut
                if character.isWhitespace {
                    space = cut
                } else {
                    // ASCII marks need a following space, which protects "3,000" and "10:30".
                    let separated = !character.isASCII || (cut < sentence.upperBound && c[cut].isWhitespace)
                    // Very early marks would leave a fragment.
                    if separated, offsets[cut] - offsets[start] >= limit / 4 {
                        if strongClauseMarks.contains(character) { strong = cut }
                        if weakClauseMarks.contains(character) { weak = cut }
                    }
                }
                index += 1
            }
            let cut = strong ?? weak ?? space ?? hard
            var end = cut
            while end > start, c[end - 1].isWhitespace { end -= 1 }
            if end > start { result.append(start..<end) }
            start = cut
            while start < sentence.upperBound, c[start].isWhitespace { start += 1 }
        }
        if start < sentence.upperBound { result.append(start..<sentence.upperBound) }
        return result
    }

    // MARK: - Start from selection

    /// Finds where to start reading for a selected phrase. Matching ignores case,
    /// whitespace differences and smart punctuation, and may span segments.
    /// Among repeats, the preferred page or section wins, then the occurrence
    /// whose surroundings best agree with `prefix` and `suffix`, then the first.
    /// A shortened quote only matches inside the preferred page or section, if
    /// one is given.
    public static func findStartSegment(
        matchingQuote quote: String,
        prefix: String = "",
        suffix: String = "",
        preferredPageOrSection: Int? = nil,
        in chapters: [TTSChapterPlan]
    ) -> TTSStartMatch? {
        let needle = fold(quote)
        if !needle.isEmpty {
            let stream = SearchStream(chapters: chapters)
            let before = fold(prefix)
            let after = fold(suffix)
            let words = needle.split(separator: space)
            // The full quote, then progressively shorter openings of at least three words.
            var attempts: [(needle: [UInt16], kind: TTSStartMatch.Kind)] = [(needle, .exact)]
            for count in stride(from: min(words.count - 1, 12), through: 3, by: -1) {
                attempts.append((Array(words.prefix(count).joined(separator: [space])), .partial))
            }
            for attempt in attempts {
                var best: (preferred: Bool, context: Int, target: TTSSeekTarget)?
                for found in occurrences(of: attempt.needle, in: stream.units) {
                    let origin = stream.origins[found]
                    let segment = chapters[origin.chapter].segments[origin.segment]
                    let preferred = segment.locator.pageOrSectionIndex == preferredPageOrSection
                    // A few opening words found elsewhere say less than where the reader pointed.
                    if attempt.kind == .partial, preferredPageOrSection != nil, !preferred { continue }
                    // A shortened needle ends inside the quote, so its suffix does not apply.
                    let end = found + attempt.needle.count
                    let context = agreement(stream.units[..<found].reversed().drop { $0 == space }, before.reversed())
                        + (attempt.kind == .exact ? agreement(stream.units[end...].drop { $0 == space }, after) : 0)
                    if let current = best, (current.preferred ? 1 : 0, current.context) >= (preferred ? 1 : 0, context) { continue }
                    // Start at the beginning of the word holding the match.
                    let word = segment.wordRanges.last { $0.location <= origin.offset }
                    let offset = word.map { origin.offset < $0.end ? $0.location : origin.offset } ?? origin.offset
                    best = (preferred, context, TTSSeekTarget(chapterIndex: origin.chapter, segmentIndex: origin.segment, charOffset: offset))
                }
                if let best { return TTSStartMatch(target: best.target, kind: attempt.kind) }
            }
        }
        guard let preferredPageOrSection else { return nil }
        for (chapter, plan) in chapters.enumerated() {
            if let segment = plan.segments.first(where: { $0.locator.pageOrSectionIndex == preferredPageOrSection }) {
                let target = TTSSeekTarget(chapterIndex: chapter, segmentIndex: segment.segmentIndex, charOffset: 0)
                return TTSStartMatch(target: target, kind: .pageOrSection)
            }
        }
        return nil
    }

    private static let space: UInt16 = 32

    /// Comparison form of one character; empty for invisible characters.
    private static func foldedUnits(_ character: Character) -> [UInt16] {
        switch character {
        case "“", "”", "„", "«", "»": return [34]
        case "‘", "’", "‚": return [39]
        case "–", "—", "‐", "‑", "−": return [45]
        case "\u{00AD}", "\u{200B}", "\u{FEFF}": return []
        default: return Array(character.lowercased().precomposedStringWithCanonicalMapping.utf16)
        }
    }

    private static func fold(_ text: String) -> [UInt16] {
        var units: [UInt16] = []
        for character in text {
            if character.isWhitespace {
                if let last = units.last, last != space { units.append(space) }
            } else {
                units += foldedUnits(character)
            }
        }
        if units.last == space { units.removeLast() }
        return units
    }

    /// Folded text of every segment, remembering where each unit came from.
    private struct SearchStream {
        var units: [UInt16] = []
        var origins: [(chapter: Int, segment: Int, offset: Int)] = []

        init(chapters: [TTSChapterPlan]) {
            for (chapter, plan) in chapters.enumerated() {
                for (segment, item) in plan.segments.enumerated() {
                    append(TTSTextPlanner.space, (chapter, segment, 0))
                    var offset = 0
                    for character in item.text {
                        if character.isWhitespace {
                            append(TTSTextPlanner.space, (chapter, segment, offset))
                        } else {
                            for unit in TTSTextPlanner.foldedUnits(character) { append(unit, (chapter, segment, offset)) }
                        }
                        offset += character.utf16.count
                    }
                }
            }
        }

        private mutating func append(_ unit: UInt16, _ origin: (Int, Int, Int)) {
            if unit == TTSTextPlanner.space, units.isEmpty || units.last == unit { return }
            units.append(unit)
            origins.append(origin)
        }
    }

    private static func occurrences(of needle: [UInt16], in haystack: [UInt16]) -> [Int] {
        guard !needle.isEmpty, haystack.count >= needle.count else { return [] }
        return (0...(haystack.count - needle.count)).filter {
            haystack[$0] == needle[0] && haystack[$0..<($0 + needle.count)].elementsEqual(needle)
        }
    }

    /// Length of the shared run at the start of two sequences.
    private static func agreement<A: Sequence, B: Sequence>(_ left: A, _ right: B) -> Int where A.Element == UInt16, B.Element == UInt16 {
        zip(left, right).prefix { $0 == $1 }.count
    }

    // MARK: - Live reload

    /// The new position of the sentence that was playing: the identical segment
    /// nearest the old position, otherwise the segment now at that position.
    public static func reconcile(
        previousText: String,
        previousChapter: Int,
        previousSegment: Int,
        in newPlans: [TTSChapterPlan]
    ) -> (chapterIndex: Int, segmentIndex: Int)? {
        let matches = newPlans.flatMap(\.segments).filter { $0.text == previousText }
        func distance(_ segment: TTSDocumentSegment) -> (Int, Int) {
            (abs(segment.chapterIndex - previousChapter), abs(segment.segmentIndex - previousSegment))
        }
        if let match = matches.min(by: { distance($0) < distance($1) }) {
            return (match.chapterIndex, match.segmentIndex)
        }
        guard !newPlans.isEmpty else { return nil }
        let chapter = min(max(previousChapter, 0), newPlans.count - 1)
        let count = newPlans[chapter].segments.count
        guard count > 0 else { return nil }
        return (chapter, min(max(previousSegment, 0), count - 1))
    }

    // MARK: - Speakable position & lookahead

    /// First position at or after `(chapter, segment, utf16Offset)` that still contains
    /// speakable characters (letters or numbers). Offsets inside a composed character
    /// sequence snap to its start.
    public static func nextSpeakablePosition(
        chapter: Int,
        segment: Int,
        utf16Offset: Int,
        in chapters: [TTSChapterPlan]
    ) -> (chapter: Int, segment: Int, offset: Int)? {
        var chapter = max(chapter, 0)
        var segment = max(segment, 0)
        var offset = max(utf16Offset, 0)
        while chapter < chapters.count {
            let segments = chapters[chapter].segments
            while segment < segments.count {
                let text = segments[segment].text as NSString
                if offset < text.length {
                    let start = text.rangeOfComposedCharacterSequence(at: offset).location
                    let remaining = text.substring(from: start)
                    if remaining.contains(where: { $0.isLetter || $0.isNumber }) {
                        return (chapter, segment, start)
                    }
                }
                segment += 1
                offset = 0
            }
            chapter += 1
            segment = 0
            offset = 0
        }
        return nil
    }

    /// Up to `count` synthesis pages immediately following `page`, planned with `budget`.
    public static func lookaheadPages(
        after page: TTSSynthesisPage,
        count: Int = 2,
        budget: TTSPageBudget = .steady,
        isolated: [Int: Set<Int>] = [:],
        in chapters: [TTSChapterPlan]
    ) -> [TTSSynthesisPage] {
        var targets: [TTSSynthesisPage] = []
        var previous = page
        for _ in 0..<max(count, 0) {
            guard chapters.indices.contains(previous.chapterIndex),
                  chapters[previous.chapterIndex].segments.indices.contains(previous.lastSegmentIndex) else { break }
            let endOffset = chapters[previous.chapterIndex].segments[previous.lastSegmentIndex].utf16Length
            guard let next = nextSpeakablePosition(
                chapter: previous.chapterIndex,
                segment: previous.lastSegmentIndex,
                utf16Offset: endOffset,
                in: chapters
            ),
            let planned = TTSSynthesisPager.page(
                in: chapters[next.chapter],
                segmentIndex: next.segment,
                offset: next.offset,
                budget: budget,
                isolated: isolated[next.chapter] ?? []
            ) else { break }
            targets.append(planned)
            previous = planned
        }
        return targets
    }
}
