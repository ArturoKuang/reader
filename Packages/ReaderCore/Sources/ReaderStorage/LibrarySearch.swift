import Foundation
import ReaderModels

/// A line of a book that has the words the reader is looking for.
public struct BookLine: Equatable, Sendable, Identifiable {
    public var entry: LibraryEntry
    public var before: String
    public var match: String
    public var after: String
    /// The words are in the order they were typed.
    public var exact: Bool
    public var position: ReadingPosition

    public var id: String { "\(entry.fingerprint)|\(position.page ?? 0)|\(before)\(match)\(after)" }
}

/// One search over the reader's notes, the books on the shelf and the words inside them.
public enum LibrarySearch {
    private static let loose: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    public static func words(_ query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Every word has to be there, in any order.
    public static func matches(_ query: String, _ text: String) -> Bool {
        let wanted = words(query)
        return !wanted.isEmpty && wanted.allSatisfy { text.range(of: $0, options: loose) != nil }
    }

    /// What the reader wrote comes before what they only marked.
    public static func notes(_ query: String, in notes: [EarlierNote]) -> [EarlierNote] {
        let own = { (note: EarlierNote) in [note.word ?? "", note.question ?? "", note.body].joined(separator: " ") }
        return notes.filter { matches(query, own($0) + " " + $0.quote) }
            .sorted { (matches(query, own($0)) ? 1 : 0, $0.updated, $0.id) > (matches(query, own($1)) ? 1 : 0, $1.updated, $1.id) }
    }

    public static func lines(_ query: String, in book: BookText, entry: LibraryEntry, limit: Int = 4) -> [BookLine] {
        let wanted = words(query)
        guard !wanted.isEmpty, limit > 0 else { return [] }
        let phrase = wanted.joined(separator: " ")
        var found: [BookLine] = []
        for (index, page) in book.pages.enumerated() {
            // Only a word split at the end of a printed line can be missing from the page as it is.
            let split = page.page != nil && page.text.contains("-\n")
            guard split || matches(query, page.text) else { continue }
            let text = page.page == nil ? page.text : NoteEchoes.unwrapped(page.text)
            text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, stop in
                guard let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), matches(query, sentence) else { return }
                let whole = sentence.range(of: phrase, options: loose)
                guard let hit = whole ?? sentence.range(of: wanted[0], options: loose) else { return }
                let position = ReadingPosition(page: page.page ?? (page.spineIndex ?? index) + 1, section: page.section, quote: sentence)
                found.append(line(sentence, hit, exact: whole != nil, entry: entry, position: position))
                if found.count(where: \.exact) >= limit { stop = true }
            }
            if found.count(where: \.exact) >= limit { break }
        }
        return Array((found.filter(\.exact) + found.filter { !$0.exact }).prefix(limit))
    }

    /// Enough of the sentence to recognise, with the words themselves always in view.
    private static func line(_ sentence: String, _ hit: Range<String.Index>, exact: Bool, entry: LibraryEntry, position: ReadingPosition) -> BookLine {
        func flat(_ text: Substring) -> String {
            text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }
        var before = flat(sentence[..<hit.lowerBound]), after = flat(sentence[hit.upperBound...])
        if before.count > 70 {
            let tail = before.suffix(60)
            before = "…" + (tail.firstIndex(of: " ").map { tail[tail.index(after: $0)...] } ?? tail)
        }
        if after.count > 110 {
            let head = after.prefix(100)
            after = (head.lastIndex(of: " ").map { head[..<$0] } ?? head) + "…"
        }
        return BookLine(entry: entry, before: before, match: flat(sentence[hit]), after: after, exact: exact, position: position)
    }
}
