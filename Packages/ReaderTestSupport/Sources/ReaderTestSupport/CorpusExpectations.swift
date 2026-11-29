import Foundation

/// What a test should observe when it opens a book. Only the fields that apply to the book are set.
///
/// `page` everywhere is 1-based and counts the book's text units the way ReaderCore's `BookText`
/// does: a PDF page, an EPUB spine item, or a Markdown section (one per heading, plus a preamble).
public struct CorpusExpectations: Codable, Equatable, Sendable {
    public var opens: Bool
    /// For books that must not open: the kind of error the app shows (`invalid-pdf`, `invalid-zip`,
    /// `missing-opf`). The app must not crash or write anything.
    public var error: String?
    public var pages: Int?
    public var toc: [CorpusTOCEntry]?
    public var text: [CorpusTextCheck]?
    /// Text a test can select and highlight without coordinates. Each `quote` occurs once in the book.
    public var quotes: [CorpusQuote]?
    /// The user password of a locked PDF.
    public var password: String?
    /// `/Rotate` of each PDF page, in page order.
    public var rotations: [Int]?
    /// Media box `[width, height]` of each PDF page, in points.
    public var pageSizes: [[Int]]?
    public var formFields: [CorpusFormField]?
    public var links: [CorpusLink]?
    public var images: [CorpusImage]?
    /// Fenced code block languages, each one SyntaxHighlighter knows.
    public var codeLanguages: [String]?
    public var math: CorpusMath?
    public var frontMatter: CorpusFrontMatter?
    public var rendition: CorpusRendition?
    /// Entry counts of a `.reader` package.
    public var entries: CorpusEntryCounts?
    /// For a new-edition book: where the older edition's quotes land.
    public var reanchor: CorpusReanchor?

    public init(
        opens: Bool,
        error: String? = nil,
        pages: Int? = nil,
        toc: [CorpusTOCEntry]? = nil,
        text: [CorpusTextCheck]? = nil,
        quotes: [CorpusQuote]? = nil,
        password: String? = nil,
        rotations: [Int]? = nil,
        pageSizes: [[Int]]? = nil,
        formFields: [CorpusFormField]? = nil,
        links: [CorpusLink]? = nil,
        images: [CorpusImage]? = nil,
        codeLanguages: [String]? = nil,
        math: CorpusMath? = nil,
        frontMatter: CorpusFrontMatter? = nil,
        rendition: CorpusRendition? = nil,
        entries: CorpusEntryCounts? = nil,
        reanchor: CorpusReanchor? = nil
    ) {
        self.opens = opens
        self.error = error
        self.pages = pages
        self.toc = toc
        self.text = text
        self.quotes = quotes
        self.password = password
        self.rotations = rotations
        self.pageSizes = pageSizes
        self.formFields = formFields
        self.links = links
        self.images = images
        self.codeLanguages = codeLanguages
        self.math = math
        self.frontMatter = frontMatter
        self.rendition = rendition
        self.entries = entries
        self.reanchor = reanchor
    }

    public static func broken(_ error: String) -> CorpusExpectations {
        CorpusExpectations(opens: false, error: error)
    }
}

/// A table-of-contents entry. Top-level entries are written as plain strings, as in the spec's
/// example (`"toc": ["Chapter 1", "Chapter 2"]`); nested ones as `{"title": …, "depth": n}`.
/// ReaderCore's EPUB reader flattens the TOC, so EPUB checks compare titles only.
public struct CorpusTOCEntry: Codable, Equatable, Sendable {
    public var title: String
    public var depth: Int

    public init(_ title: String, depth: Int = 0) {
        self.title = title
        self.depth = depth
    }

    private enum CodingKeys: String, CodingKey { case title, depth }

    public init(from decoder: Decoder) throws {
        if let title = try? decoder.singleValueContainer().decode(String.self) {
            self.init(title)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(String.self, forKey: .title), depth: try c.decode(Int.self, forKey: .depth))
    }

    public func encode(to encoder: Encoder) throws {
        if depth == 0 {
            var single = encoder.singleValueContainer()
            try single.encode(title)
        } else {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(title, forKey: .title)
            try c.encode(depth, forKey: .depth)
        }
    }
}

public struct CorpusTextCheck: Codable, Equatable, Sendable {
    public var page: Int
    public var contains: String

    public init(page: Int, contains: String) {
        self.page = page
        self.contains = contains
    }
}

public struct CorpusQuote: Codable, Equatable, Sendable {
    public var page: Int
    public var quote: String
    public var prefix: String
    public var suffix: String

    public init(page: Int, quote: String, prefix: String, suffix: String) {
        self.page = page
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
    }

    public var sentence: String { prefix + quote + suffix }
}

public struct CorpusFormField: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, checkbox, choice }
    public var name: String
    public var kind: Kind
    public var value: String

    public init(name: String, kind: Kind, value: String) {
        self.name = name
        self.kind = kind
        self.value = value
    }
}

/// A link in the book. EPUB: an `<a href>` (`target` is the href). Markdown: a wiki link (`target`
/// is the link target as written). `resolves` says whether the target exists.
public struct CorpusLink: Codable, Equatable, Sendable {
    public var page: Int
    public var text: String
    public var target: String
    public var resolves: Bool

    public init(page: Int, text: String, target: String, resolves: Bool) {
        self.page = page
        self.text = text
        self.target = target
        self.resolves = resolves
    }
}

/// An image reference as written in the book, and whether the file it points to exists.
public struct CorpusImage: Codable, Equatable, Sendable {
    public var page: Int
    public var src: String
    public var exists: Bool

    public init(page: Int, src: String, exists: Bool) {
        self.page = page
        self.src = src
        self.exists = exists
    }
}

public struct CorpusMath: Codable, Equatable, Sendable {
    public var inline: Int
    public var block: Int

    public init(inline: Int, block: Int) {
        self.inline = inline
        self.block = block
    }
}

public struct CorpusFrontMatter: Codable, Equatable, Sendable {
    public var title: String
    public var tags: [String]

    public init(title: String, tags: [String]) {
        self.title = title
        self.tags = tags
    }
}

/// EPUB rendition properties from the package document and stylesheet.
public struct CorpusRendition: Codable, Equatable, Sendable {
    public var language: String
    /// `rendition:layout` (`reflowable` or `pre-paginated`).
    public var layout: String
    /// Spine `page-progression-direction` (`ltr`, `rtl`), or `default`.
    public var direction: String
    /// CSS `writing-mode` of the text (`horizontal-tb`, `vertical-rl`).
    public var writingMode: String

    public init(language: String, layout: String = "reflowable", direction: String = "default", writingMode: String = "horizontal-tb") {
        self.language = language
        self.layout = layout
        self.direction = direction
        self.writingMode = writingMode
    }
}

public struct CorpusEntryCounts: Codable, Equatable, Sendable {
    public var notes: Int
    public var highlights: Int
    public var words: Int
    public var lookups: Int
    public var marks: Int
    public var bookmarks: Int
    /// Highlight colors used, 1–6.
    public var colors: [Int]

    public init(notes: Int, highlights: Int, words: Int, lookups: Int, marks: Int, bookmarks: Int, colors: [Int]) {
        self.notes = notes
        self.highlights = highlights
        self.words = words
        self.lookups = lookups
        self.marks = marks
        self.bookmarks = bookmarks
        self.colors = colors
    }
}

public struct CorpusReanchor: Codable, Equatable, Sendable {
    /// Id of the older edition whose quotes are re-found in this book.
    public var from: String
    public var results: [CorpusReanchorResult]

    public init(from: String, results: [CorpusReanchorResult]) {
        self.from = from
        self.results = results
    }
}

/// One anchor made in the older edition and where ReaderCore's `Reanchorer` finds it in the new one.
public struct CorpusReanchorResult: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        /// Found with the same prefix and suffix.
        case exactContext
        /// Found by the quote alone; the context changed.
        case quoteOnly
        /// Not found; the app lists it as unresolved.
        case unresolved
    }

    public var quote: String
    public var prefix: String
    public var suffix: String
    /// Page in the older edition.
    public var page: Int
    public var outcome: Outcome
    /// Page in the new edition; nil when unresolved.
    public var newPage: Int?

    public init(quote: String, prefix: String, suffix: String, page: Int, outcome: Outcome, newPage: Int?) {
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
        self.page = page
        self.outcome = outcome
        self.newPage = newPage
    }
}
