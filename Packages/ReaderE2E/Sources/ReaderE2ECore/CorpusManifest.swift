import Foundation

public enum BookFormat: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case pdf
    case epub
    case markdown
    case reader

    public static func parse(_ raw: String) -> BookFormat? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "pdf": return .pdf
        case "epub": return .epub
        case "markdown", "md": return .markdown
        case "reader", ".reader": return .reader
        default: return nil
        }
    }
}

public enum StorageMode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case sidecar
    case fallback
    case vault

    public static func parse(_ raw: String) -> StorageMode? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sidecar": return .sidecar
        case "fallback": return .fallback
        case "vault": return .vault
        default: return nil
        }
    }
}

public struct CorpusTextExpect: Codable, Equatable, Sendable {
    public var page: Int?
    public var contains: String

    public init(page: Int? = nil, contains: String) {
        self.page = page
        self.contains = contains
    }
}

public struct CorpusQuote: Codable, Equatable, Sendable {
    public var page: Int?
    public var quote: String
    public var prefix: String?
    public var suffix: String?

    public init(page: Int? = nil, quote: String, prefix: String? = nil, suffix: String? = nil) {
        self.page = page
        self.quote = quote
        self.prefix = prefix
        self.suffix = suffix
    }
}

public struct CorpusExpect: Codable, Equatable, Sendable {
    public var opens: Bool?
    public var error: String?
    public var pages: Int?
    public var toc: [String]?
    public var text: [CorpusTextExpect]?
    public var quotes: [CorpusQuote]?

    public init(
        opens: Bool? = nil,
        error: String? = nil,
        pages: Int? = nil,
        toc: [String]? = nil,
        text: [CorpusTextExpect]? = nil,
        quotes: [CorpusQuote]? = nil
    ) {
        self.opens = opens
        self.error = error
        self.pages = pages
        self.toc = toc
        self.text = text
        self.quotes = quotes
    }

    private enum CodingKeys: String, CodingKey {
        case opens, error, pages, toc, text, quotes
    }

    private struct TOCEntryObject: Decodable {
        var title: String
    }

    private enum TOCEntry: Decodable {
        case string(String)
        case object(TOCEntryObject)

        var title: String {
            switch self {
            case .string(let value): return value
            case .object(let obj): return obj.title
            }
        }

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let str = try? single.decode(String.self) {
                self = .string(str)
            } else {
                self = .object(try single.decode(TOCEntryObject.self))
            }
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        opens = try c.decodeIfPresent(Bool.self, forKey: .opens)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        pages = try c.decodeIfPresent(Int.self, forKey: .pages)
        toc = try c.decodeIfPresent([TOCEntry].self, forKey: .toc)?.map(\.title)
        text = try c.decodeIfPresent([CorpusTextExpect].self, forKey: .text)
        quotes = try c.decodeIfPresent([CorpusQuote].self, forKey: .quotes)
    }
}

public struct CorpusBook: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var file: String
    public var format: BookFormat
    public var tier: String
    public var platforms: [String]
    public var tags: [String]
    public var sha256: String?
    public var variants: [String: String]?
    public var expect: CorpusExpect?

    public init(
        id: String,
        file: String,
        format: BookFormat,
        tier: String = "S",
        platforms: [String] = ["mac"],
        tags: [String] = [],
        sha256: String? = nil,
        variants: [String: String]? = nil,
        expect: CorpusExpect? = nil
    ) {
        self.id = id
        self.file = file
        self.format = format
        self.tier = tier
        self.platforms = platforms
        self.tags = tags
        self.sha256 = sha256
        self.variants = variants
        self.expect = expect
    }

    private enum CodingKeys: String, CodingKey {
        case id, file, format, tier, platforms, tags, sha256, variants, expect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        file = try c.decode(String.self, forKey: .file)
        let rawFormat = try c.decode(String.self, forKey: .format)
        guard let parsedFormat = BookFormat.parse(rawFormat) else {
            throw DecodingError.dataCorruptedError(
                forKey: .format,
                in: c,
                debugDescription: "Unknown corpus book format '\(rawFormat)'"
            )
        }
        format = parsedFormat
        tier = try c.decodeIfPresent(String.self, forKey: .tier) ?? "S"
        platforms = try c.decodeIfPresent([String].self, forKey: .platforms) ?? ["mac"]
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        variants = try c.decodeIfPresent([String: String].self, forKey: .variants)
        expect = try c.decodeIfPresent(CorpusExpect.self, forKey: .expect)
    }

    public func resolvedPath(corpusRoot: String) -> String {
        if file.hasPrefix("/") {
            return file
        }
        let direct = URL(fileURLWithPath: corpusRoot).appendingPathComponent(file).standardizedFileURL.path
        if FileManager.default.fileExists(atPath: direct) {
            return direct
        }
        if file.hasPrefix("generated/") {
            let env = ProcessInfo.processInfo.environment
            if let override = env["READER_CORPUS_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
                let candidate = URL(fileURLWithPath: override).appendingPathComponent(file).standardizedFileURL.path
                if FileManager.default.fileExists(atPath: candidate) {
                    return candidate
                }
            }
            let repoRoot = URL(fileURLWithPath: corpusRoot)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let defaultGenerated = repoRoot
                .appendingPathComponent("build/corpus")
                .appendingPathComponent(file)
                .standardizedFileURL.path
            if FileManager.default.fileExists(atPath: defaultGenerated) {
                return defaultGenerated
            }
        }
        return direct
    }

    public func resolvedVariantPath(name: String, corpusRoot: String) -> String? {
        guard let rel = variants?[name] else { return nil }
        if rel.hasPrefix("/") { return rel }
        return URL(fileURLWithPath: corpusRoot).appendingPathComponent(rel).standardizedFileURL.path
    }
}

public struct CorpusManifest: Equatable, Sendable {
    public var version: Int
    public var books: [CorpusBook]
    public var rootDirectory: String

    public init(version: Int = 1, books: [CorpusBook], rootDirectory: String = "") {
        self.version = version
        self.books = books
        self.rootDirectory = rootDirectory
    }

    private struct ManifestObject: Decodable {
        var version: Int?
        var books: [CorpusBook]
    }

    public static func load(from path: String) throws -> CorpusManifest {
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        return try parse(data: data, rootDirectory: url.deletingLastPathComponent().path)
    }

    public static func parse(data: Data, rootDirectory: String = "") throws -> CorpusManifest {
        let decoder = JSONDecoder()
        if let object = try? decoder.decode(ManifestObject.self, from: data) {
            return CorpusManifest(
                version: object.version ?? 1,
                books: object.books,
                rootDirectory: rootDirectory
            )
        }
        let array = try decoder.decode([CorpusBook].self, from: data)
        return CorpusManifest(version: 1, books: array, rootDirectory: rootDirectory)
    }

    public func matching(_ filter: BooksFilter, platform: String = "mac") -> [CorpusBook] {
        books.filter { book in
            guard book.platforms.contains(platform) else { return false }
            if let formats = filter.formats, !formats.isEmpty, !formats.contains(book.format) {
                return false
            }
            if let tiers = filter.tiers, !tiers.isEmpty, !tiers.contains(book.tier) {
                return false
            }
            if let requiredTags = filter.tags, !requiredTags.isEmpty {
                for tag in requiredTags where !book.tags.contains(tag) {
                    return false
                }
            }
            if let excludeTags = filter.excludeTags, !excludeTags.isEmpty {
                for tag in excludeTags where book.tags.contains(tag) {
                    return false
                }
            }
            if let ids = filter.ids, !ids.isEmpty, !ids.contains(book.id) {
                return false
            }
            return true
        }
    }
}

public struct BooksFilter: Equatable, Sendable {
    public var formats: [BookFormat]?
    public var tiers: [String]?
    public var tags: [String]?
    public var excludeTags: [String]?
    public var ids: [String]?

    public init(
        formats: [BookFormat]? = nil,
        tiers: [String]? = nil,
        tags: [String]? = nil,
        excludeTags: [String]? = nil,
        ids: [String]? = nil
    ) {
        self.formats = formats
        self.tiers = tiers
        self.tags = tags
        self.excludeTags = excludeTags
        self.ids = ids
    }

    /// Parses CLI `--books` filter expressions such as `pdf,epub`, `id:pdf-text-10p`, `tier:S`, `tag:text-layer`.
    public static func parseCLIFilter(_ raw: String) -> BooksFilter {
        var formats: [BookFormat] = []
        var tiers: [String] = []
        var tags: [String] = []
        var ids: [String] = []

        for token in raw.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }) {
            if token.hasPrefix("format:") {
                if let fmt = BookFormat.parse(String(token.dropFirst("format:".count))) {
                    formats.append(fmt)
                }
            } else if token.hasPrefix("tier:") {
                tiers.append(String(token.dropFirst("tier:".count)))
            } else if token.hasPrefix("tag:") {
                tags.append(String(token.dropFirst("tag:".count)))
            } else if token.hasPrefix("id:") {
                ids.append(String(token.dropFirst("id:".count)))
            } else if let fmt = BookFormat.parse(token) {
                formats.append(fmt)
            } else {
                ids.append(token)
            }
        }
        return BooksFilter(
            formats: formats.isEmpty ? nil : formats,
            tiers: tiers.isEmpty ? nil : tiers,
            tags: tags.isEmpty ? nil : tags,
            ids: ids.isEmpty ? nil : ids
        )
    }

    public func intersecting(_ other: BooksFilter) -> BooksFilter {
        let mergedFormats: [BookFormat]? = {
            switch (formats, other.formats) {
            case let (a?, b?): return a.filter { b.contains($0) }
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }()
        let mergedTiers: [String]? = {
            switch (tiers, other.tiers) {
            case let (a?, b?): return a.filter { b.contains($0) }
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }()
        let mergedTags: [String]? = {
            let combined = (tags ?? []) + (other.tags ?? [])
            return combined.isEmpty ? nil : Array(Set(combined)).sorted()
        }()
        let mergedExclude: [String]? = {
            let combined = (excludeTags ?? []) + (other.excludeTags ?? [])
            return combined.isEmpty ? nil : Array(Set(combined)).sorted()
        }()
        let mergedIDs: [String]? = {
            switch (ids, other.ids) {
            case let (a?, b?): return a.filter { b.contains($0) }
            case let (a?, nil): return a
            case let (nil, b?): return b
            case (nil, nil): return nil
            }
        }()
        return BooksFilter(
            formats: mergedFormats,
            tiers: mergedTiers,
            tags: mergedTags,
            excludeTags: mergedExclude,
            ids: mergedIDs
        )
    }
}

/// Matrix cell configuration from `testdata/matrix.json` (spec §10).
public struct MatrixCell: Codable, Equatable, Sendable {
    public var id: String
    public var format: BookFormat?
    public var storage: StorageMode?
    public var appearance: AppearanceMode?
    public var reduceMotion: Bool?

    public init(
        id: String,
        format: BookFormat? = nil,
        storage: StorageMode? = nil,
        appearance: AppearanceMode? = nil,
        reduceMotion: Bool? = nil
    ) {
        self.id = id
        self.format = format
        self.storage = storage
        self.appearance = appearance
        self.reduceMotion = reduceMotion
    }
}

public struct MatrixConfig: Codable, Equatable, Sendable {
    public var tier: String
    public var cells: [MatrixCell]

    public init(tier: String = "pr", cells: [MatrixCell] = []) {
        self.tier = tier
        self.cells = cells
    }

    public static func load(from path: String) throws -> MatrixConfig {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return try JSONDecoder().decode(MatrixConfig.self, from: data)
    }
}

/// One expanded execution case: flow × optional book × storage mode.
public struct ExpandedFlowCase: Equatable, Sendable {
    public var flow: FlowFile
    public var book: CorpusBook?
    public var storage: StorageMode
    public var corpusRoot: String
    public var manifestBooks: [CorpusBook]
    public var appearance: AppearanceMode?
    public var reduceMotion: Bool?

    public init(
        flow: FlowFile,
        book: CorpusBook?,
        storage: StorageMode,
        corpusRoot: String = "",
        manifestBooks: [CorpusBook] = [],
        appearance: AppearanceMode? = nil,
        reduceMotion: Bool? = nil
    ) {
        self.flow = flow
        self.book = book
        self.storage = storage
        self.corpusRoot = corpusRoot
        self.manifestBooks = manifestBooks
        self.appearance = appearance
        self.reduceMotion = reduceMotion
    }

    public var displayName: String {
        let base = flow.header.name ?? URL(fileURLWithPath: flow.sourcePath).deletingPathExtension().lastPathComponent
        let bookPart = book?.id ?? "no-book"
        return "\(base) [\(bookPart) / \(storage.rawValue)]"
    }

    public var slug: (flow: String, book: String, storage: String) {
        let flowName = URL(fileURLWithPath: flow.sourcePath)
            .deletingPathExtension()
            .lastPathComponent
        return (
            flow: sanitizeSlug(flowName.isEmpty ? (flow.header.name ?? "flow") : flowName),
            book: sanitizeSlug(book?.id ?? "default"),
            storage: storage.rawValue
        )
    }

    public func baseVariables(bookPathOverride: String? = nil) -> [String: String] {
        var vars = flow.header.env
        vars["storage"] = storage.rawValue
        if let book {
            vars["book.id"] = book.id
            vars["book.format"] = book.format.rawValue
            vars["book.tier"] = book.tier
            let resolvedPath = bookPathOverride ?? book.resolvedPath(corpusRoot: corpusRoot)
            vars["book.path"] = resolvedPath
            vars["book.stem"] = URL(fileURLWithPath: resolvedPath).deletingPathExtension().lastPathComponent
            var queryAllowed = CharacterSet.alphanumerics
            queryAllowed.insert(charactersIn: "-._~")
            vars["book.path.encoded"] = resolvedPath.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? resolvedPath
            if let pages = book.expect?.pages {
                vars["book.pages"] = String(pages)
            }
            if let expectedError = book.expect?.error {
                vars["book.error"] = expectedError
            }
            if let quotes = book.expect?.quotes {
                if let firstQuote = quotes.first {
                    vars["book.quote"] = firstQuote.quote
                    if let prefix = firstQuote.prefix { vars["book.quote.prefix"] = prefix }
                    if let suffix = firstQuote.suffix { vars["book.quote.suffix"] = suffix }
                    if let page = firstQuote.page { vars["book.quote.page"] = String(page) }
                }
                if quotes.count > 1 {
                    vars["book.quote2"] = quotes[1].quote
                    if let page = quotes[1].page { vars["book.quote2.page"] = String(page) }
                }
            }
        }
        return vars
    }
}

public enum FlowExpander {
    public static func filterByTags(
        flows: [FlowFile],
        includeTags: Set<String>,
        excludeTags: Set<String>
    ) -> [FlowFile] {
        flows.filter { flow in
            let tags = Set(flow.header.tags)
            if !includeTags.isEmpty && tags.isDisjoint(with: includeTags) {
                return false
            }
            if !excludeTags.isEmpty && !tags.isDisjoint(with: excludeTags) {
                return false
            }
            return true
        }
    }

    public static func expand(
        flows: [FlowFile],
        manifest: CorpusManifest?,
        cliBooksFilter: BooksFilter? = nil,
        cliStorageModes: [StorageMode]? = nil,
        includeTags: Set<String> = [],
        excludeTags: Set<String> = []
    ) -> [ExpandedFlowCase] {
        let selectedFlows = filterByTags(
            flows: flows,
            includeTags: includeTags,
            excludeTags: excludeTags
        )
        var cases: [ExpandedFlowCase] = []
        for flow in selectedFlows {
            let storages: [StorageMode] = {
                let headerStorages = flow.header.storage ?? [.sidecar]
                if let cli = cliStorageModes, !cli.isEmpty {
                    let filtered = headerStorages.filter { cli.contains($0) }
                    return filtered
                }
                return headerStorages
            }()

            if let booksHeader = flow.header.books {
                guard let manifest else { continue }
                let effectiveFilter = cliBooksFilter.map { booksHeader.intersecting($0) } ?? booksHeader
                let matchedBooks = manifest.matching(effectiveFilter)
                for book in matchedBooks {
                    for storage in storages {
                        cases.append(ExpandedFlowCase(
                            flow: flow,
                            book: book,
                            storage: storage,
                            corpusRoot: manifest.rootDirectory,
                            manifestBooks: manifest.books
                        ))
                    }
                }
            } else {
                for storage in storages {
                    cases.append(ExpandedFlowCase(
                        flow: flow,
                        book: nil,
                        storage: storage,
                        corpusRoot: manifest?.rootDirectory ?? "",
                        manifestBooks: manifest?.books ?? []
                    ))
                }
            }
        }
        return cases
    }
}

private func sanitizeSlug(_ raw: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
    let collapsed = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return collapsed.isEmpty ? "item" : collapsed
}
