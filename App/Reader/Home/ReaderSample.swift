import Foundation
import ReaderCore

/// A local, annotatable copy. Looking at the Library alone creates no files.
enum ReaderSample {
    static let title = "A Field Guide to Gravity"
    private static let resource = Bundle.main.url(forResource: "gravity", withExtension: "md")

    /// An imported copy may have the same artwork. Only the managed path changes sync behavior.
    static let fingerprint: String? = {
        guard let resource, let bytes = try? Data(contentsOf: resource) else { return nil }
        return "sha256:" + SHA256.hex(bytes)
    }()

    static var url: URL {
        URL(fileURLWithPath: AppEnvironment.current.paths.support, isDirectory: true)
            .appendingPathComponent("Samples", isDirectory: true)
            .appendingPathComponent(title + ".md")
    }

    static func matches(_ book: URL) -> Bool {
        guard book.lastPathComponent == title + ".md" else { return false }
        let expected = url
        return book.standardizedFileURL.path == expected.standardizedFileURL.path
            || book.resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path
    }

    static func prepare() throws -> URL {
        let destination = url
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) { return destination }
        guard let source = resource else {
            throw CocoaError(.fileNoSuchFile)
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: destination)
        return destination
    }
}
