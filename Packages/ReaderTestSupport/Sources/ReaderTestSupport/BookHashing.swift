import CryptoKit
import Foundation

public enum CorpusHashError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case unsupportedFileType(String)

    public var description: String {
        switch self {
        case .notFound(let path): return "\(path): no such file or directory"
        case .unsupportedFileType(let path): return "\(path): not a regular file or directory (symlinks are not followed)"
        }
    }
}

public enum CorpusHash {
    /// Lowercase hex SHA-256 of a file, streamed in 1 MB chunks so a 300 MB book stays out of memory.
    ///
    /// A directory (a `.reader` package) hashes as the SHA-256 of its sorted listing, one line per
    /// regular file below it: `<relative path>\t<file sha256>\n`. Symlinks are rejected.
    public static func sha256(of url: URL) throws -> String {
        switch try kind(url) {
        case .typeRegular:
            return try fileSHA256(url)
        case .typeDirectory:
            var listing = ""
            for (path, hash) in try fileHashes(under: url).sorted(by: { $0.key < $1.key }) {
                listing += "\(path)\t\(hash)\n"
            }
            return hex(SHA256.hash(data: Data(listing.utf8)))
        default:
            throw CorpusHashError.unsupportedFileType(url.path)
        }
    }

    public static func sha256(of data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    /// SHA-256 of every regular file below `root`, keyed by `/`-separated path relative to `root`.
    public static func fileHashes(under root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        try walk(root, prefix: "") { url, path in
            result[path] = try fileSHA256(url)
        }
        return result
    }

    static func walk(_ directory: URL, prefix: String, visit: (URL, String) throws -> Void) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        for name in names {
            let url = directory.appendingPathComponent(name)
            let path = prefix.isEmpty ? name : prefix + "/" + name
            switch try kind(url) {
            case .typeDirectory: try walk(url, prefix: path, visit: visit)
            case .typeRegular: try visit(url, path)
            default: throw CorpusHashError.unsupportedFileType(url.path)
            }
        }
    }

    static func kind(_ url: URL) throws -> FileAttributeType {
        // attributesOfItem does not follow a symlink at the leaf.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType else {
            throw CorpusHashError.notFound(url.path)
        }
        return type
    }

    private static func fileSHA256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }

    private static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

/// Top-level convenience for `CorpusHash.sha256(of:)`.
public func sha256(of url: URL) throws -> String {
    try CorpusHash.sha256(of: url)
}

/// Top-level convenience for `CorpusHash.sha256(of:)`.
public func sha256(of data: Data) -> String {
    CorpusHash.sha256(of: data)
}

/// Snapshot of a folder of books or an explicit list of book URLs, to prove a run did not change
/// any book bytes (spec section 4, "Book bytes are checked"). Take it before the run, call `verify()` after.
public struct BookHashGuard: Equatable, Sendable {
    public let root: URL
    /// SHA-256 per entry, keyed by path relative to `root` (directory mode) or standardized path (file-set mode).
    public let hashes: [String: String]
    /// When non-nil, only these book URLs (files or `.reader` directories) are checked, so sibling sidecars
    /// created during a test run do not trigger false positives.
    public let watchedURLs: [URL]?

    public init(root: URL, hashes: [String: String], watchedURLs: [URL]? = nil) {
        self.root = root
        self.hashes = hashes
        self.watchedURLs = watchedURLs
    }

    public static func snapshot(_ root: URL) throws -> BookHashGuard {
        BookHashGuard(root: root, hashes: try CorpusHash.fileHashes(under: root))
    }

    /// Snapshots a specific set of book files (or `.reader` directories). Useful when books sit in a
    /// writable scratch folder where Reader will create sibling `.reader` sidecar folders.
    public static func snapshot(books urls: [URL], root: URL? = nil) throws -> BookHashGuard {
        let base = (root ?? urls.first?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/")).standardizedFileURL
        let normalized = urls.map(\.standardizedFileURL)
        var map: [String: String] = [:]
        for url in normalized {
            let key = relativeKey(for: url, base: base)
            map[key] = try CorpusHash.sha256(of: url)
        }
        return BookHashGuard(root: base, hashes: map, watchedURLs: normalized)
    }

    public func changes() throws -> BookHashChanges {
        if let watchedURLs {
            var modified: [String] = []
            var removed: [String] = []
            for url in watchedURLs {
                let key = Self.relativeKey(for: url, base: root)
                guard let expected = hashes[key] else { continue }
                do {
                    let current = try CorpusHash.sha256(of: url)
                    if current != expected { modified.append(key) }
                } catch CorpusHashError.notFound {
                    removed.append(key)
                }
            }
            return BookHashChanges(modified: modified.sorted(), removed: removed.sorted(), added: [])
        }
        let now = try CorpusHash.fileHashes(under: root)
        let before = Set(hashes.keys), after = Set(now.keys)
        return BookHashChanges(
            modified: before.intersection(after).filter { hashes[$0] != now[$0] }.sorted(),
            removed: before.subtracting(after).sorted(),
            added: after.subtracting(before).sorted()
        )
    }

    /// Throws `BookHashChanges` naming each changed, removed, or added file.
    public func verify() throws {
        let found = try changes()
        if !found.isEmpty { throw found }
    }

    private static func relativeKey(for url: URL, base: URL) -> String {
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        if url.path.hasPrefix(prefix) {
            return String(url.path.dropFirst(prefix.count))
        }
        return url.path
    }
}

public struct BookHashChanges: Error, Equatable, Sendable, CustomStringConvertible {
    public var modified: [String]
    public var removed: [String]
    public var added: [String]

    public init(modified: [String] = [], removed: [String] = [], added: [String] = []) {
        self.modified = modified
        self.removed = removed
        self.added = added
    }

    public var isEmpty: Bool { modified.isEmpty && removed.isEmpty && added.isEmpty }

    public var description: String {
        if isEmpty { return "book bytes unchanged" }
        var lines = ["book bytes changed:"]
        lines += modified.map { "  modified \($0)" }
        lines += removed.map { "  removed \($0)" }
        lines += added.map { "  added \($0)" }
        return lines.joined(separator: "\n")
    }
}
