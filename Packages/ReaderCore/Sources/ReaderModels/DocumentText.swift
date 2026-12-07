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
