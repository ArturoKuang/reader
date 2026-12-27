import Foundation
import ReaderModels

/// Where another device left off in a book.
public struct PlaceElsewhere: Equatable, Sendable {
    /// "your phone", as it goes after "last read on".
    public var device: String
    public var read: String
    public var line: String?
    public var section: String?
    public var position: ReadingPosition

    public init(device: String, read: String, line: String?, section: String?, position: ReadingPosition) {
        self.device = device
        self.read = read
        self.line = line
        self.section = section
        self.position = position
    }
}

public extension LibraryIndex {
    /// The books to show, the last one read first. A book that has moved away is left out until
    /// it is found again. `elsewhere` holds the places of other devices by fingerprint.
    func shelf(fs: FileSystem, elsewhere: [String: PlaceElsewhere] = [:]) -> [LibraryEntry] {
        var seen = Set<String>()
        let documents = documents.map { entry in
            guard let place = elsewhere[entry.fingerprint], place.read > entry.lastRead else { return entry }
            var entry = entry
            (entry.read, entry.line, entry.section, entry.readOn) = (place.read, place.line, place.section, place.device)
            return entry
        }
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

    /// "Struggle for existence · last read on your phone".
    var lastPlace: String? {
        let place = section.flatMap { $0.isEmpty || $0 == line ? nil : $0 }
        guard let readOn else { return place }
        return place.map { "\($0) · last read on \(readOn)" } ?? "Last read on \(readOn)"
    }
}
