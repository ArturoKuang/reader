import Foundation
import ReaderModels

/// A sentence of the open book, in reading order.
public struct EchoSentence: Equatable, Sendable {
    public var text: String
    /// The page, or the part of a book without pages.
    public var place: Int

    public init(text: String, place: Int) {
        self.text = text
        self.place = place
    }
}

/// A line that touches something the reader already wrote about somewhere else.
public struct NoteEcho: Equatable, Sendable, Identifiable {
    public var note: EarlierNote
    public var quote: String
    public var place: Int

    public var id: String { note.fingerprint + note.id }

    public init(note: EarlierNote, quote: String, place: Int) {
        self.note = note
        self.quote = quote
        self.place = place
    }
}

/// Finds where the reader's earlier notes come up again in the open book. Every note is shown
/// at most once, where it fits best, so the page stays quiet. It compares words on this device.
public enum NoteEchoes {
    /// Marks this close together would read as noise.
    static let apart = 8
    /// Within about three pages of a note, the reader still remembers writing it.
    static let fresh = 40

    /// The sentences long enough to be about something.
    public static func sentences(in book: BookText) -> [EchoSentence] {
        book.pages.enumerated().flatMap { index, page -> [EchoSentence] in
            var found: [EchoSentence] = []
            // A page of a PDF breaks its text at every printed line. Elsewhere a line is a paragraph.
            let whole = page.page == nil ? page.text : unwrapped(page.text)
            whole.enumerateSubstrings(in: whole.startIndex..., options: .bySentences) { sentence, _, _, _ in
                guard let text = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), text.split(whereSeparator: \.isWhitespace).count >= 5 else { return }
                found.append(EchoSentence(text: text, place: page.page ?? (page.spineIndex ?? index) + 1))
            }
            return found
        }
    }

    /// Joins printed lines back into sentences. A line well short of the others, such as a heading
    /// or the last line of a paragraph, still ends there.
    static func unwrapped(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let full = (lines.map(\.count).max() ?? 0) * 3 / 5
        var joined = ""
        for (index, line) in lines.enumerated() {
            joined += line
            guard index + 1 < lines.count else { break }
            let next = lines[index + 1]
            // The title at the top of a page is in capitals, and the text under it goes on from the page before.
            let title = !line.contains(where: \.isLowercase)
            if line.isEmpty || next.isEmpty || (line.count < full && (title || next.first?.isLowercase != true)) {
                joined += "\n"
            } else if line.hasSuffix("-"), next.first?.isLowercase == true {
                joined.removeLast()
            } else {
                joined += " "
            }
        }
        return joined
    }

    public static func find(in sentences: [EchoSentence], notes: [EarlierNote], here: String, limit: Int = 60) -> [NoteEcho] {
        let candidates = notes.filter { $0.word == nil }.map { note in
            (note: note, passage: RelatedNotes.stems(note.quote), said: RelatedNotes.stems([note.question ?? "", note.body].joined(separator: " ")))
        }
        let vocabulary = candidates.reduce(into: Set<String>()) { $0.formUnion($1.passage); $0.formUnion($1.said) }
        guard !vocabulary.isEmpty, sentences.count > 1 else { return [] }
        var places: [String: [Int]] = [:]
        for (index, sentence) in sentences.enumerated() {
            for stem in RelatedNotes.stems(sentence.text).intersection(vocabulary) { places[stem, default: []].append(index) }
        }
        // 1 for a word in a single sentence, 0 for a word in all of them.
        let scale = log(Double(sentences.count))
        func weight(_ stem: String) -> Double { 1 - log(Double(places[stem]?.count ?? 1)) / scale }

        // Where this book's own notes are.
        var lines: [String: [Int]] = [:]
        for candidate in candidates where candidate.note.fingerprint == here {
            lines[candidate.note.id] = sentences.indices.filter { covers(candidate.note, sentences[$0]) }
        }
        let taken = Set(lines.values.joined())

        var best: [(index: Int, score: Double, note: EarlierNote)] = []
        for candidate in candidates {
            let own = candidate.note.fingerprint == here ? lines[candidate.note.id] ?? [] : []
            let subject = candidate.passage.intersection(candidate.said)
            var scores: [Int: (total: Double, shared: Int, subject: Bool)] = [:]
            for stem in candidate.passage.union(candidate.said) {
                let value = weight(stem)
                let named = stem.count >= 4 && value >= 0.5 && subject.contains(stem)
                for index in places[stem] ?? [] {
                    var score = scores[index] ?? (0, 0, false)
                    score.total += value
                    score.shared += 1
                    score.subject = score.subject || named
                    scores[index] = score
                }
            }
            let fitting = scores.filter { index, score in
                guard !taken.contains(index), own.allSatisfy({ abs($0 - index) > fresh }) else { return false }
                return (score.shared >= 2 && score.total >= 1.1) || (score.subject && score.total >= 0.5)
            }
            guard let top = fitting.max(by: { ($0.value.total, -$0.key) < ($1.value.total, -$1.key) }) else { continue }
            best.append((top.key, top.value.total, candidate.note))
        }

        var kept: [(index: Int, score: Double, note: EarlierNote)] = []
        for echo in best.sorted(by: { ($0.score, -$0.index, $0.note.updated) > ($1.score, -$1.index, $1.note.updated) }) {
            guard kept.count < limit else { break }
            if kept.allSatisfy({ abs($0.index - echo.index) >= apart }) { kept.append(echo) }
        }
        return kept.sorted { $0.index < $1.index }.map { NoteEcho(note: $0.note, quote: sentences[$0.index].text, place: sentences[$0.index].place) }
    }

    /// The sentence already has a note of its own.
    private static func covers(_ note: EarlierNote, _ sentence: EchoSentence) -> Bool {
        if let page = note.position.page, page != sentence.place { return false }
        return LooseText.range(of: sentence.text, in: note.quote) != nil || LooseText.range(of: note.quote, in: sentence.text) != nil
    }
}
