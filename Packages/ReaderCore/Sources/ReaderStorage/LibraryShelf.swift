import Foundation
import ReaderModels

/// What the Welcome screen shows about a recent book besides its name and cover.
public struct LibraryShelfSummary: Equatable, Sendable {
    public var vaultBacked: Bool
    /// The saved page, when the reader is past the first one.
    public var page: Int?

    public init(vaultBacked: Bool, page: Int?) {
        self.vaultBacked = vaultBacked
        self.page = page
    }

    /// Summaries for `bookPaths`, keyed by path. Books the library does not know are omitted.
    public static func summaries(for bookPaths: [String], index: LibraryIndex, fs: FileSystem) -> [String: LibraryShelfSummary] {
        var result: [String: LibraryShelfSummary] = [:]
        for path in bookPaths {
            let entries = index.documents.filter { $0.bookPath == path }
            guard let entry = entries.first else { continue }
            let statePath = Paths.join(entry.sidecarPath, "state.json")
            let state = (try? fs.read(statePath)).flatMap { try? JSONDecoder().decode(ViewState.self, from: $0) }
            let vaultBacked = entries.contains { $0.vaultBookFolder != nil }
                || fs.exists(Paths.join(entry.sidecarPath, ".reader-state.json"))
            var page = state.flatMap { $0.page > 1 ? $0.page : nil }
            if page == nil, vaultBacked {
                let folder = entry.vaultBookFolder ?? entry.sidecarPath
                let saved = VaultBookSettings.load(bookFolder: folder, fs: fs).view.page
                if saved > 1 { page = saved }
            }
            result[path] = LibraryShelfSummary(vaultBacked: vaultBacked, page: page)
        }
        return result
    }
}
