import Foundation

public struct TextSlice: Equatable, Sendable {
    public var page: Int?
    public var spineIndex: Int?
    public var section: String?
    public var text: String
    public var markdownSection: Int?
    public var anchorID: String?

    public init(page: Int? = nil, spineIndex: Int? = nil, section: String? = nil, text: String, markdownSection: Int? = nil, anchorID: String? = nil) {
        self.markdownSection = markdownSection
        self.anchorID = anchorID
        self.page = page
        self.spineIndex = spineIndex
        self.section = section
        self.text = text
    }
}

public struct TextCorpus: Equatable, Sendable {
    public var slices: [TextSlice]
    public init(slices: [TextSlice]) { self.slices = slices }
}

public struct BookPage: Equatable, Sendable, Codable {
    public var marker: String
    public var section: String?
    public var text: String
    public var page: Int?
    public var spineIndex: Int?

    public init(marker: String, section: String? = nil, text: String, page: Int? = nil, spineIndex: Int? = nil) {
        self.marker = marker
        self.section = section
        self.text = text
        self.page = page
        self.spineIndex = spineIndex
    }
}

public struct BookText: Equatable, Sendable, Codable {
    public var title: String
    public var pages: [BookPage]

    public init(title: String, pages: [BookPage]) {
        self.title = title
        self.pages = pages
    }

    /// How much of the text is behind a place `scroll` of the way through a page or chapter, counted from 1.
    public func fraction(page number: Int, scroll: Double) -> Double? {
        let sizes = pages.map(\.text.utf8.count), total = sizes.reduce(0, +)
        guard total > 0, sizes.indices.contains(number - 1) else { return nil }
        return (Double(sizes[..<(number - 1)].reduce(0, +)) + Double(sizes[number - 1]) * min(max(scroll, 0), 1)) / Double(total)
    }

    /// The words before a line near that place, if they are needed to tell it from the same line elsewhere in the chapter.
    public func lead(of line: String, page number: Int, scroll: Double) -> String? {
        guard !line.isEmpty, pages.indices.contains(number - 1) else { return nil }
        let text = pages[number - 1].text as NSString
        var found: [Int] = [], from = 0
        while from < text.length {
            let range = text.range(of: line, range: NSRange(location: from, length: text.length - from))
            guard range.location != NSNotFound else { break }
            found.append(range.location)
            from = NSMaxRange(range)
        }
        let here = scroll * Double(text.length)
        guard found.count > 1, let start = found.min(by: { abs(Double($0) - here) < abs(Double($1) - here) }) else { return nil }
        return text.substring(with: NSRange(location: max(start - 40, 0), length: min(start, 40)))
    }

    public func corpus() -> TextCorpus {
        TextCorpus(slices: pages.map {
            TextSlice(page: $0.page, spineIndex: $0.spineIndex, section: $0.section, text: $0.text)
        })
    }
}

/// A character position within a page (PDF) or section (EPUB/Markdown) for starting Read Aloud.
public struct TTSTextPosition: Equatable, Sendable {
    public var pageOrSection: Int
    public var utf16Offset: Int

    public init(pageOrSection: Int, utf16Offset: Int) {
        self.pageOrSection = pageOrSection
        self.utf16Offset = utf16Offset
    }
}
