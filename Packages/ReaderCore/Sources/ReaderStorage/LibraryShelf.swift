import Foundation
import ReaderModels

public extension LibraryIndex {
    /// The books to show, the last one read first. A book that has moved away is left out until
    /// it is found again.
    func shelf(fs: FileSystem) -> [LibraryEntry] {
        var seen = Set<String>()
        // The index grows at its end, so of two books read in the same second the later one wins.
        return documents.reversed().sorted { $0.lastRead > $1.lastRead }.filter { entry in
            guard entry.hidden != true, seen.insert(entry.bookPath).inserted, seen.insert(entry.fingerprint).inserted else { return false }
            return fs.exists(entry.bookPath)
        }
    }

    mutating func hide(fingerprint: String) {
        for at in documents.indices where documents[at].fingerprint == fingerprint { documents[at].hidden = true }
    }
}

public extension LibraryEntry {
    /// Opening a book counts as reading it.
    var lastRead: String { max(read ?? "", updated) }
}
