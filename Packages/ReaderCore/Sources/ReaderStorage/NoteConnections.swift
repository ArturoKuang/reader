import Foundation
import ReaderModels

/// A link from one of the reader's notes to another, in this book or any other.
public struct NoteConnection: Equatable, Sendable, Identifiable {
    /// The start of the other note, so the link says something wherever Markdown is read.
    public var label: String
    public var fingerprint: String
    public var noteID: String
    public var path: String

    public var id: String { fingerprint + noteID }

    public init(label: String, fingerprint: String, noteID: String, path: String) {
        self.label = label
        self.fingerprint = fingerprint
        self.noteID = noteID
        self.path = path
    }

    public init(to note: EarlierNote) {
        let words = NoteLibrary.flowing(note.body)
        let short = words.count > 60 ? words.prefix(60).split(separator: " ").dropLast().joined(separator: " ") + "…" : words
        self.init(label: short.filter { !"[]`".contains($0) }, fingerprint: note.fingerprint, noteID: note.id, path: note.bookPath)
    }

    var markdown: String {
        "↔ [\(label)](\(ReaderLink(path: path, id: noteID, fingerprint: fingerprint).url))"
    }

    init?(markdown line: String) {
        guard line.hasPrefix("↔ ["), line.hasSuffix(")"), let middle = line.range(of: "](reader://", options: .backwards) else { return nil }
        let url = String(line[line.index(middle.lowerBound, offsetBy: 2)...].dropLast())
        guard let link = ReaderLink.parse(url), let id = link.id, let fingerprint = link.fingerprint else { return nil }
        self.init(label: String(line[line.index(line.startIndex, offsetBy: 3)..<middle.lowerBound]), fingerprint: fingerprint, noteID: id, path: link.path)
    }
}

/// What a note says, taken apart: the question it answers, the reader's own words, and the
/// notes it is connected to. All three are plain Markdown in the note, so they survive the
/// sidecar, the vault and sync without a field of their own.
public struct NoteText: Equatable, Sendable {
    public var question: String?
    public var words: String
    public var connections: [NoteConnection]

    public init(question: String? = nil, words: String, connections: [NoteConnection] = []) {
        self.question = question
        self.words = words
        self.connections = connections
    }

    public init(_ body: String) {
        var lines = body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var found: [NoteConnection] = []
        while let last = lines.last {
            let line = last.trimmingCharacters(in: .whitespaces)
            if let connection = NoteConnection(markdown: line) {
                found.insert(connection, at: 0)
            } else if !line.isEmpty {
                break
            }
            lines.removeLast()
        }
        let split = NoteQuestion.split(found.isEmpty ? body : lines.joined(separator: "\n"))
        self.init(question: split.question, words: split.body, connections: found)
    }

    /// What the reader wrote, without the links to other notes.
    public var said: String { NoteQuestion.join(question: question ?? "", body: words) }

    /// Other words with the same connections.
    public func saying(_ text: String) -> NoteText {
        let next = NoteText(text)
        return NoteText(question: next.question, words: next.words, connections: connections)
    }

    public var markdown: String {
        guard !connections.isEmpty else { return said }
        return ([said].filter { !$0.isEmpty } + [connections.map(\.markdown).joined(separator: "\n")]).joined(separator: "\n\n")
    }

    /// The same note connected to another one, or no longer connected to it.
    public func toggling(_ connection: NoteConnection) -> NoteText {
        var next = self
        if connections.contains(where: { $0.id == connection.id }) {
            next.connections.removeAll { $0.id == connection.id }
        } else {
            next.connections.append(connection)
        }
        return next
    }
}

public extension Array where Element == EarlierNote {
    /// A connection is written in one of the two notes and counts for both.
    func connected(to note: EarlierNote) -> [EarlierNote] {
        let own = Set(note.connections.map(\.id))
        let address = note.fingerprint + note.id
        return filter { other in
            let key = other.fingerprint + other.id
            return key != address && (own.contains(key) || other.connections.contains { $0.id == address })
        }
    }
}
