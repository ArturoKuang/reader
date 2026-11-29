import Foundation

/// Resolves paths for committed tier S books (`testdata/corpus`) and generated tier M/L books and
/// sidecar annotation sets (`$READER_CORPUS_DIR`, defaulting to `<repoRoot>/build/corpus`).
public struct CorpusPaths: Equatable, Sendable {
    public static let generatedDirEnvKey = "READER_CORPUS_DIR"
    public static let defaultGeneratedRelativePath = "build/corpus"

    public let repoRoot: URL
    public let generatedRoot: URL

    public init(
        repoRoot: URL,
        generatedRoot: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.repoRoot = repoRoot.standardizedFileURL
        self.generatedRoot = (generatedRoot ?? Self.resolveGeneratedRoot(repoRoot: self.repoRoot, environment: environment)).standardizedFileURL
    }

    /// Resolves `$READER_CORPUS_DIR` if set and non-empty (relative paths resolve against `repoRoot`),
    /// otherwise `<repoRoot>/build/corpus`.
    public static func resolveGeneratedRoot(
        repoRoot: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let root = repoRoot.standardizedFileURL
        if let raw = environment[generatedDirEnvKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            if raw.hasPrefix("/") {
                return URL(fileURLWithPath: raw).standardizedFileURL
            }
            return root.appendingPathComponent(raw).standardizedFileURL
        }
        return root.appendingPathComponent(defaultGeneratedRelativePath).standardizedFileURL
    }

    public var corpusRoot: URL {
        repoRoot.appendingPathComponent("testdata/corpus")
    }

    public var manifestURL: URL {
        corpusRoot.appendingPathComponent("manifest.json")
    }

    public var smallRoot: URL {
        corpusRoot.appendingPathComponent("small")
    }

    public var generatedBooksRoot: URL {
        generatedRoot.appendingPathComponent("generated")
    }

    public var annotationsRoot: URL {
        generatedRoot.appendingPathComponent("annotations")
    }

    public func loadManifest() throws -> CorpusManifest {
        try CorpusManifest.load(repoRoot: repoRoot)
    }

    public func root(for tier: CorpusTier) -> URL {
        switch tier {
        case .small: return corpusRoot
        case .medium, .large: return generatedRoot
        }
    }

    public func url(for book: CorpusBook) -> URL {
        root(for: book.tier).appendingPathComponent(book.file)
    }

    public func url(for resource: CorpusResource, tier: CorpusTier) -> URL {
        root(for: tier).appendingPathComponent(resource.file)
    }

    /// Location of a generated sidecar package for `book` with `entryCount` entries (0, 50, or 2,000).
    public func annotationPackageURL(for book: CorpusBook, entryCount: Int) -> URL {
        annotationsRoot
            .appendingPathComponent(book.id)
            .appendingPathComponent("\(entryCount).reader")
    }

    /// Resolves the new-edition variant of `book`, if any.
    public func newEditionURL(for book: CorpusBook, in manifest: CorpusManifest) -> URL? {
        guard let next = manifest.newEdition(for: book) else { return nil }
        return url(for: next)
    }
}
