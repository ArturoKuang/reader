import Foundation

/// `testdata/corpus/manifest.json`: every test book, where it lives, and what a test should see
/// when it opens it. Checks that use the corpus read books only through this manifest.
public struct CorpusManifest: Codable, Equatable, Sendable {
    /// Repo-relative path of the manifest.
    public static let relativePath = "testdata/corpus/manifest.json"

    public var version: Int
    /// Entry counts of the generated sidecar packages per text-bearing book (0, 50, 2,000).
    public var annotationCounts: [Int]
    public var books: [CorpusBook]

    public init(version: Int = 1, annotationCounts: [Int], books: [CorpusBook]) {
        self.version = version
        self.annotationCounts = annotationCounts
        self.books = books
    }

    public static func load(repoRoot: URL) throws -> CorpusManifest {
        try decode(Data(contentsOf: repoRoot.appendingPathComponent(relativePath)))
    }

    public static func decode(_ data: Data) throws -> CorpusManifest {
        try JSONDecoder().decode(CorpusManifest.self, from: data)
    }

    /// The committed byte form: pretty-printed, sorted keys, unescaped slashes, final newline.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self) + Data("\n".utf8)
    }

    public func book(id: String) -> CorpusBook? {
        books.first { $0.id == id }
    }

    public func newEdition(for book: CorpusBook) -> CorpusBook? {
        guard let target = book.variants?.newEdition else { return nil }
        return self.book(id: target) ?? books.first { $0.file == target }
    }

    public func url(for book: CorpusBook, repoRoot: URL, generatedRoot: URL? = nil) -> URL {
        CorpusPaths(repoRoot: repoRoot, generatedRoot: generatedRoot).url(for: book)
    }

    /// Walks up from `startingAt` to find the repository root containing `testdata/corpus/manifest.json`.
    public static func findRepoRoot(startingAt url: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)) -> URL? {
        var current = url.standardizedFileURL
        while true {
            let candidate = current.appendingPathComponent(relativePath)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return current
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { return nil }
            current = parent
        }
    }

    public func books(matching filter: CorpusFilter) -> [CorpusBook] {
        books.filter(filter.matches)
    }

    public func books(
        format: CorpusFormat? = nil,
        tier: CorpusTier? = nil,
        tags: Set<String> = [],
        excludedTags: Set<String> = [],
        platform: CorpusPlatform? = nil,
        opens: Bool? = nil
    ) -> [CorpusBook] {
        books(matching: CorpusFilter(
            formats: format.map { [$0] },
            tiers: tier.map { [$0] },
            tags: tags,
            excludedTags: excludedTags,
            platform: platform,
            opens: opens
        ))
    }
}

/// Selects books. Nil sets match everything; `tags` must all be present; `excludedTags` must all be absent.
public struct CorpusFilter: Equatable, Sendable {
    public var formats: Set<CorpusFormat>?
    public var tiers: Set<CorpusTier>?
    public var tags: Set<String>
    public var excludedTags: Set<String>
    public var platform: CorpusPlatform?
    public var opens: Bool?

    public init(
        formats: Set<CorpusFormat>? = nil,
        tiers: Set<CorpusTier>? = nil,
        tags: Set<String> = [],
        excludedTags: Set<String> = [],
        platform: CorpusPlatform? = nil,
        opens: Bool? = nil
    ) {
        self.formats = formats
        self.tiers = tiers
        self.tags = tags
        self.excludedTags = excludedTags
        self.platform = platform
        self.opens = opens
    }

    public func matches(_ book: CorpusBook) -> Bool {
        let bookTags = Set(book.tags)
        if let formats, !formats.contains(book.format) { return false }
        if let tiers, !tiers.contains(book.tier) { return false }
        if let platform, !book.platforms.contains(platform) { return false }
        if let opens, book.expect.opens != opens { return false }
        return tags.isSubset(of: bookTags) && excludedTags.isDisjoint(with: bookTags)
    }
}

public enum CorpusFormat: String, Codable, CaseIterable, Sendable {
    case pdf
    case epub
    case markdown
    /// A `.reader` notes package opened directly ("Reader Notes" document type).
    case readerNotes = "reader"
}

/// S: committed under `testdata/corpus/small`, each book at most 64 KB.
/// M and L: generated into `$READER_CORPUS_DIR` (default `build/corpus`) by `Scripts/make-corpus.swift --tier L`.
public enum CorpusTier: String, Codable, CaseIterable, Sendable {
    case small = "S"
    case medium = "M"
    case large = "L"
}

public enum CorpusPlatform: String, Codable, CaseIterable, Sendable {
    case mac
    case phone
}

public struct CorpusBook: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// Tier S: relative to `testdata/corpus`. Tier M and L: relative to `$READER_CORPUS_DIR`.
    /// A `.reader` book is a directory.
    public var file: String
    public var format: CorpusFormat
    public var tier: CorpusTier
    public var platforms: [CorpusPlatform]
    public var tags: [String]
    /// `CorpusHash.sha256(of:)` of `file`. Always set for tier S; generated tiers leave it out.
    public var sha256: String?
    /// Files the book needs next to it (images, wiki-link targets, the book of a `.reader` package),
    /// in the same root as `file` and inside the book's folder.
    public var resources: [CorpusResource]
    public var variants: CorpusVariants?
    public var expect: CorpusExpectations

    public init(
        id: String,
        file: String,
        format: CorpusFormat,
        tier: CorpusTier,
        platforms: [CorpusPlatform],
        tags: [String],
        sha256: String? = nil,
        resources: [CorpusResource] = [],
        variants: CorpusVariants? = nil,
        expect: CorpusExpectations
    ) {
        self.id = id
        self.file = file
        self.format = format
        self.tier = tier
        self.platforms = platforms
        self.tags = tags
        self.sha256 = sha256
        self.resources = resources
        self.variants = variants
        self.expect = expect
    }

    private enum CodingKeys: String, CodingKey {
        case id, file, format, tier, platforms, tags, sha256, resources, variants, expect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        file = try c.decode(String.self, forKey: .file)
        format = try c.decode(CorpusFormat.self, forKey: .format)
        tier = try c.decode(CorpusTier.self, forKey: .tier)
        platforms = try c.decode([CorpusPlatform].self, forKey: .platforms)
        tags = try c.decode([String].self, forKey: .tags)
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        resources = try c.decodeIfPresent([CorpusResource].self, forKey: .resources) ?? []
        variants = try c.decodeIfPresent(CorpusVariants.self, forKey: .variants)
        expect = try c.decode(CorpusExpectations.self, forKey: .expect)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(file, forKey: .file)
        try c.encode(format, forKey: .format)
        try c.encode(tier, forKey: .tier)
        try c.encode(platforms, forKey: .platforms)
        try c.encode(tags, forKey: .tags)
        try c.encodeIfPresent(sha256, forKey: .sha256)
        if !resources.isEmpty { try c.encode(resources, forKey: .resources) }
        try c.encodeIfPresent(variants, forKey: .variants)
        try c.encode(expect, forKey: .expect)
    }

    /// Last path component of `file`, e.g. `text-10p.pdf` or `Survey.reader`.
    public var fileName: String { (file as NSString).lastPathComponent }
}

public struct CorpusResource: Codable, Equatable, Sendable {
    public var file: String
    public var sha256: String

    public init(file: String, sha256: String) {
        self.file = file
        self.sha256 = sha256
    }
}

public struct CorpusVariants: Codable, Equatable, Sendable {
    /// Id of the book that is a new edition of this one. Its `expect.reanchor` says where each of
    /// this book's quotes should land after the bytes are swapped under the same file name.
    public var newEdition: String?

    public init(newEdition: String? = nil) {
        self.newEdition = newEdition
    }
}
