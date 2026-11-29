import Foundation
import ReaderCore
import ReaderTestSupport

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw Failure(message()) }
}

func bytes(_ string: String) -> Data { Data(string.utf8) }

/// Deterministic SVG diagram used in EPUB image fixtures and Markdown local images.
func diagramSVG(_ index: Int) -> String {
    let width = 40 + (index % 5) * 16
    let hue = (index * 37) % 360
    return """
    <svg xmlns="http://www.w3.org/2000/svg" width="120" height="40" viewBox="0 0 120 40">
    <rect width="120" height="40" fill="#f4f1ea"/>
    <rect x="8" y="12" width="\(width)" height="16" fill="hsl(\(hue),45%,42%)"/>
    <text x="10" y="36" font-size="9" fill="#222">Chart \(index)</text>
    </svg>
    """
}

/// Validates expectations against extracted plain-text pages and TOC entries.
func validateExpectations(
    _ expect: CorpusExpectations,
    pages: [String],
    toc: [CorpusTOCEntry] = [],
    compareTOCDepth: Bool = false,
    id: String
) throws {
    try require(expect.opens, "\(id): expected broken book")
    if let expectedPages = expect.pages {
        try require(pages.count == expectedPages, "\(id): expected \(expectedPages) pages, found \(pages.count)")
    }
    if let expectedTOC = expect.toc {
        if compareTOCDepth {
            try require(toc == expectedTOC, "\(id): expected TOC \(expectedTOC), found \(toc)")
        } else {
            let actualTitles = toc.map(\.title)
            let expectedTitles = expectedTOC.map(\.title)
            try require(actualTitles == expectedTitles, "\(id): expected TOC \(expectedTitles), found \(actualTitles)")
        }
    }
    for check in expect.text ?? [] {
        try require(
            pages.indices.contains(check.page - 1) && pages[check.page - 1].contains(check.contains),
            "\(id): missing text on page \(check.page): \(check.contains)"
        )
    }
    let fullText = pages.joined(separator: "\n")
    for anchor in expect.quotes ?? [] {
        try require(
            pages.indices.contains(anchor.page - 1),
            "\(id): quote page \(anchor.page) out of range (pages=\(pages.count))"
        )
        let pageText = pages[anchor.page - 1]
        try require(
            pageText.components(separatedBy: anchor.sentence).count == 2,
            "\(id): quote sentence missing or ambiguous on page \(anchor.page): \(anchor.sentence)"
        )
        try require(
            fullText.components(separatedBy: anchor.quote).count == 2,
            "\(id): quote '\(anchor.quote)' must be unique across the entire book"
        )
    }
}

/// Runs `ReaderCore.Reanchorer.locate` on `corpus` and verifies every expected re-anchor result.
func validateReanchor(_ reanchor: CorpusReanchor, in corpus: TextCorpus, id: String) throws {
    for expected in reanchor.results {
        let hit = Reanchorer.locate(
            quote: expected.quote,
            prefix: expected.prefix,
            suffix: expected.suffix,
            in: corpus
        )
        switch expected.outcome {
        case .unresolved:
            try require(hit == nil, "\(id): expected '\(expected.quote)' to be unresolved, got \(String(describing: hit))")
        case .exactContext, .quoteOnly:
            guard let hit else {
                throw Failure("\(id): expected '\(expected.quote)' to resolve as \(expected.outcome.rawValue), got nil")
            }
            let expectedConfidence: ReanchorHit.Confidence = expected.outcome == .exactContext ? .exactContext : .quoteOnly
            try require(
                hit.confidence == expectedConfidence,
                "\(id): '\(expected.quote)' resolved as \(hit.confidence.rawValue), expected \(expectedConfidence.rawValue)"
            )
            let actualPage = hit.page
                ?? hit.spineIndex.map { $0 + 1 }
                ?? hit.cfi.flatMap { MarkdownAnchor(value: $0)?.sectionIndex }.map { $0 + 1 }
            try require(
                actualPage == expected.newPage,
                "\(id): '\(expected.quote)' landed on page \(String(describing: actualPage)), expected \(String(describing: expected.newPage))"
            )
        }
    }
}

/// Collects tier S files (enforcing the 64 KiB cap) and tier L manifest metadata, then emits `manifest.json`.
final class CorpusBuilder {
    static let tierSMaxBytes = 65_536
    static let annotationCounts = [0, 50, 2000]

    let root: URL
    var books: [CorpusBook] = []
    private var payloads: [String: Data] = [:]

    init(root: URL) { self.root = root }

    @discardableResult
    func putSmallFile(_ file: String, _ data: Data) throws -> CorpusResource {
        try require(
            file.hasPrefix("small/") &&
                file.components(separatedBy: "/").allSatisfy { ![".", "..", ""].contains($0) },
            "Invalid tier S path: \(file)"
        )
        try require(data.count <= Self.tierSMaxBytes, "\(file): \(data.count) bytes exceeds tier S limit (\(Self.tierSMaxBytes))")
        try require(payloads[file] == nil, "Duplicate tier S path: \(file)")
        let url = root.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        payloads[file] = data
        return CorpusResource(file: file, sha256: CorpusHash.sha256(of: data))
    }

    @discardableResult
    func addSmallBook(
        id: String,
        file: String,
        format: CorpusFormat,
        tags: [String],
        data: Data,
        expect: CorpusExpectations,
        resources: [CorpusResource] = [],
        variants: CorpusVariants? = nil
    ) throws -> CorpusResource {
        let written = try putSmallFile(file, data)
        let platforms: [CorpusPlatform] = (format == .pdf || format == .epub) ? [.mac, .phone] : [.mac]
        books.append(CorpusBook(
            id: id,
            file: file,
            format: format,
            tier: .small,
            platforms: platforms,
            tags: tags,
            sha256: written.sha256,
            resources: resources,
            variants: variants,
            expect: expect
        ))
        return written
    }

    func addSmallPackage(
        id: String,
        directory: String,
        memberRelativePaths: [String],
        sibling: CorpusResource,
        expect: CorpusExpectations
    ) throws {
        var total = 0
        for rel in memberRelativePaths {
            let full = "\(directory)/\(rel)"
            guard let data = payloads[full] else {
                throw Failure("\(id): missing package member \(full)")
            }
            total += data.count
        }
        try require(total <= Self.tierSMaxBytes, "\(directory): package (\(total) bytes) exceeds tier S limit")
        let dirURL = root.appendingPathComponent(directory)
        let digest = try CorpusHash.sha256(of: dirURL)
        books.append(CorpusBook(
            id: id,
            file: directory,
            format: .readerNotes,
            tier: .small,
            platforms: [.mac],
            tags: ["direct-open", "all-entry-types"],
            sha256: digest,
            resources: [sibling],
            expect: expect
        ))
    }

    func addGeneratedBook(
        id: String,
        file: String,
        format: CorpusFormat,
        tier: CorpusTier = .large,
        tags: [String],
        expect: CorpusExpectations
    ) throws {
        try require(tier != .small, "\(id): generated book must be tier M or L")
        let platforms: [CorpusPlatform] = (format == .pdf || format == .epub) ? [.mac, .phone] : [.mac]
        books.append(CorpusBook(
            id: id,
            file: file,
            format: format,
            tier: tier,
            platforms: platforms,
            tags: tags,
            sha256: nil,
            resources: [],
            variants: nil,
            expect: expect
        ))
    }

    func finish() throws -> CorpusManifest {
        try require(Set(books.map(\.id)).count == books.count, "Duplicate manifest book id")
        try require(Set(books.map(\.file)).count == books.count, "Duplicate manifest file path")

        var covered = Set<String>()
        for book in books {
            try require(book.expect.opens || book.expect.error != nil, "\(book.id): broken book must set expect.error")
            guard book.tier == .small else { continue }
            guard let expectedHash = book.sha256 else {
                throw Failure("\(book.id): tier S book missing sha256")
            }
            let bookURL = root.appendingPathComponent(book.file)
            let actualHash = try CorpusHash.sha256(of: bookURL)
            try require(actualHash == expectedHash, "\(book.id): stale sha256")

            if book.format == .readerNotes {
                let prefix = book.file + "/"
                for path in payloads.keys where path.hasPrefix(prefix) {
                    covered.insert(path)
                }
            } else {
                try require(payloads[book.file] != nil, "\(book.id): missing payload \(book.file)")
                covered.insert(book.file)
            }
            for resource in book.resources {
                guard let payload = payloads[resource.file] else {
                    throw Failure("\(book.id): missing resource \(resource.file)")
                }
                try require(CorpusHash.sha256(of: payload) == resource.sha256, "\(book.id): stale resource hash for \(resource.file)")
                covered.insert(resource.file)
            }
            if let nextID = book.variants?.newEdition {
                guard let next = books.first(where: { $0.id == nextID }) else {
                    throw Failure("\(book.id): newEdition '\(nextID)' not found in manifest")
                }
                try require(next.expect.reanchor?.from == book.id, "\(next.id): expect.reanchor.from must be \(book.id)")
            }
        }

        let unlisted = Set(payloads.keys).subtracting(covered).sorted()
        try require(unlisted.isEmpty, "Unlisted tier S files: \(unlisted.joined(separator: ", "))")

        let manifest = CorpusManifest(
            version: 1,
            annotationCounts: Self.annotationCounts,
            books: books.sorted { $0.id < $1.id }
        )
        let encoded = try manifest.encoded()
        try encoded.write(to: root.appendingPathComponent("manifest.json"))
        return manifest
    }
}
