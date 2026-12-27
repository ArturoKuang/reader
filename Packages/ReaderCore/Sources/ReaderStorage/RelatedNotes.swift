import Foundation
import ReaderModels

/// A note, or a word kept with its meaning, from any book in the library.
public struct EarlierNote: Equatable, Sendable, Identifiable {
    public var id: String
    public var bookTitle: String
    public var bookPath: String
    public var fingerprint: String
    /// The book's own words the note is about. For a kept word, the sentence it was in.
    public var quote: String
    /// What the reader wrote, or the meaning they kept.
    public var body: String
    public var word: String?
    public var question: String?
    public var connections: [NoteConnection]
    public var position: ReadingPosition
    public var updated: String

    public init(
        id: String, bookTitle: String, bookPath: String, fingerprint: String, quote: String, body: String,
        word: String? = nil, question: String? = nil, connections: [NoteConnection] = [], position: ReadingPosition = ReadingPosition(page: 1), updated: String = ""
    ) {
        self.id = id
        self.bookTitle = bookTitle
        self.bookPath = bookPath
        self.fingerprint = fingerprint
        self.quote = quote
        self.body = body
        self.word = word
        self.question = question
        self.connections = connections
        self.position = position
        self.updated = updated
    }
}

public struct RelatedNote: Equatable, Sendable, Identifiable {
    public var note: EarlierNote
    /// Why it is shown: the part of the note's own passage that touches this one.
    public var reason: String
    public var score: Double

    public var id: String { note.fingerprint + note.id }

    public init(note: EarlierNote, reason: String, score: Double) {
        self.note = note
        self.reason = reason
        self.score = score
    }
}

/// Finds the reader's own earlier writing about the passage in front of them. It compares
/// words, runs on this device and needs no model.
public enum RelatedNotes {
    static let ignored: Set<String> = Set("""
    the a an and or of to in is are was were be been being it its that this these those for not no nor with as at by on so but if then than \
    he she they you we i his her their our your my me him them us who whom whose which what when where why how all any some each every both few \
    more most much many such only own same other another one two three first last from into over under about after before again against between \
    through during above below up down out off here there have has had having do does did doing done can could will would shall should may might \
    must also just even still yet very too quite rather because while although though however therefore thus hence since until upon within without \
    thing things something anything nothing way ways make makes made making take takes taken get gets got give gives given go goes going come comes \
    say says said saying mean means meant see seen know known think thought like well new old good great little long people person time times year years \
    day days part parts place case cases kind sort lot lots really never always often sometimes perhaps already almost enough else ever
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// A light stem, so "checks", "checked" and "checking" agree.
    public static func stem(_ word: String) -> String {
        var value = word.lowercased().folding(options: [.diacriticInsensitive], locale: nil)
        for ending in ["ations", "ation", "ments", "ment", "ingly", "ings", "ing", "edly", "ies", "ied", "ed", "ly", "es", "s", "e"]
        where value.count - ending.count >= 4 && value.hasSuffix(ending) {
            value.removeLast(ending.count)
            if ending == "ies" || ending == "ied" { value += "y" }
            break
        }
        // "stopping" and "stop".
        if value.count > 4, let last = value.last, value.dropLast().last == last, !"aeiouls".contains(last) { value.removeLast() }
        return value
    }

    public static func words(in text: String) -> [(surface: String, stem: String)] {
        text.split { !$0.isLetter && $0 != "’" && $0 != "'" }.compactMap { part in
            var surface = part.trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
            if surface.hasSuffix("'s") || surface.hasSuffix("’s") { surface.removeLast(2) }
            guard surface.count > 2, !ignored.contains(surface.lowercased()) else { return nil }
            return (surface, stem(surface))
        }
    }

    static func stems(_ text: String) -> Set<String> { Set(words(in: text).map(\.stem)) }

    /// `here` is the fingerprint of the open book.
    public static func find(for passage: String, in notes: [EarlierNote], here: String, excluding: String? = nil, limit: Int = 2) -> [RelatedNote] {
        let wanted = stems(passage)
        guard !wanted.isEmpty, limit > 0 else { return [] }
        let indexed = notes.map { note in
            (note: note, passage: stems([note.quote, note.word ?? ""].joined(separator: " ")), said: stems([note.body, note.question ?? ""].joined(separator: " ")))
        }
        // A word most notes share says little about any of them.
        var seen: [String: Int] = [:]
        for item in indexed { for term in item.passage.union(item.said) { seen[term, default: 0] += 1 } }
        func weight(_ term: String) -> Double { 1 / Double(max(seen[term] ?? 1, 1)).squareRoot() }

        func isHere(_ note: EarlierNote) -> Bool {
            note.fingerprint == here && touches(passage, note.word == nil ? note.quote : "")
        }
        let linked = Set(notes.filter { $0.id == excluding ? $0.fingerprint == here : isHere($0) }
            .flatMap { notes.connected(to: $0) }.map { $0.fingerprint + $0.id })

        let found: [RelatedNote] = indexed.compactMap { item in
            let note = item.note
            guard note.id != excluding else { return nil }
            if isHere(note) { return RelatedNote(note: note, reason: "You wrote this here", score: 100) }
            if linked.contains(note.fingerprint + note.id) { return RelatedNote(note: note, reason: "You connected these", score: 50) }
            let inPassage = wanted.intersection(item.passage)
            let inWords = wanted.intersection(item.said).subtracting(inPassage)
            if let word = note.word, stems(word).isSubset(of: wanted), !stems(word).isEmpty {
                return RelatedNote(note: note, reason: "You kept “\(word)”", score: 1.5)
            }
            // One shared word is chance unless it is unusual. Two or more are a subject.
            let shared = inPassage.count + inWords.count
            let unusual = inPassage.union(inWords).contains { $0.count >= 5 && (seen[$0] ?? 0) <= 3 && item.said.contains($0) }
            guard shared >= 2 || (shared == 1 && unusual) else { return nil }
            let score = inPassage.reduce(0) { $0 + weight($1) } + inWords.reduce(0) { $0 + weight($1) * 0.8 }
            guard score >= 0.7 else { return nil }
            return RelatedNote(note: note, reason: reason(note: note, wanted: wanted), score: score)
        }
        return Array(found.sorted { ($0.score, $0.note.updated, $0.id) > ($1.score, $1.note.updated, $1.id) }.prefix(limit))
    }

    /// The clause of the note's passage that shares the most with this one, or else the shared word.
    static func reason(note: EarlierNote, wanted: Set<String>) -> String {
        let clauses = note.quote.split { ",;:.!?—()\n".contains($0) }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let best = clauses.map { (text: $0, shared: stems($0).intersection(wanted).count) }.max { $0.shared < $1.shared }
        if let best, best.shared > 0 { return "“\(shorten(best.text, to: 46, keeping: wanted))”" }
        let term = words(in: [note.question ?? "", note.body].joined(separator: " ")).first { wanted.contains($0.stem) }?.surface
        return term.map { "Also about “\($0.lowercased())”" } ?? "Related"
    }

    /// Keeps the shared word in view when a clause is too long to show whole.
    static func shorten(_ text: String, to limit: Int, keeping wanted: Set<String>) -> String {
        guard text.count > limit else { return text }
        let words = text.split(separator: " ").map(String.init)
        let hit = words.firstIndex { !stems($0).isDisjoint(with: wanted) } ?? 0
        var first = hit
        var last = hit
        var length = words[hit].count
        while true {
            var grew = false
            if last + 1 < words.count, length + words[last + 1].count + 1 <= limit { last += 1; length += words[last].count + 1; grew = true }
            if first > 0, length + words[first - 1].count + 1 <= limit { first -= 1; length += words[first].count + 1; grew = true }
            if !grew { break }
        }
        return (first > 0 ? "…" : "") + words[first...last].joined(separator: " ") + (last + 1 < words.count ? "…" : "")
    }

    private static func touches(_ passage: String, _ quote: String) -> Bool {
        guard quote.contains(where: \.isLetter) else { return false }
        return LooseText.range(of: quote, in: passage) != nil || LooseText.range(of: passage, in: quote) != nil
    }
}

/// A note can open with the question it answers. The question is the bold first line, so the
/// file stays readable anywhere Markdown is and needs no new field.
public enum NoteQuestion {
    public static func join(question: String, body: String) -> String {
        let asked = question.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacingOccurrences(of: "**", with: "")
        let said = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty else { return said }
        return said.isEmpty ? "**\(asked)**" : "**\(asked)**\n\n\(said)"
    }

    public static func split(_ body: String) -> (question: String?, body: String) {
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces), first.hasPrefix("**"), first.hasSuffix("**"), first.count > 4,
              lines.count > 2, lines[1].trimmingCharacters(in: .whitespaces).isEmpty else { return (nil, body) }
        let asked = String(first.dropFirst(2).dropLast(2))
        // Reader's own bold headings are not questions, and neither is a line with two bold parts.
        guard !asked.contains("**"), asked != "Recall Checkpoint" else { return (nil, body) }
        return (asked, lines.dropFirst(2).joined(separator: "\n").trimmingCharacters(in: .newlines))
    }
}
