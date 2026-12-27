import Foundation
import ReaderFormats
import ReaderModels

/// Notes that share a subject, wherever they were written.
public struct NoteIdea: Equatable, Sendable, Identifiable {
    public var name: String
    public var notes: [EarlierNote]

    public var id: String { name }
    public var books: Int { Set(notes.map(\.fingerprint)).count }

    public init(name: String, notes: [EarlierNote]) {
        self.name = name
        self.notes = notes
    }
}

/// Sorts notes into subjects by the words they share. It runs on this device and gives the same
/// answer every time, so a note does not wander from group to group.
public enum NoteIdeas {
    public static let rest = "Everything else"

    private struct Item {
        var note: EarlierNote
        var strength: [String: Double]
        var surfaces: [String: [String]]
        var phrases: [String: Set<String>]
    }

    public static func group(_ notes: [EarlierNote], limit: Int = 12) -> [NoteIdea] {
        let items = notes.sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }.map(item)
        var left = Array(items.indices)
        var ideas: [(name: String, members: [Int])] = []
        while ideas.count < limit, let stem = subject(of: left.map { items[$0] }) {
            let members = left.filter { items[$0].strength[stem] != nil }
            ideas.append((name(stem, members.map { items[$0] }), members))
            left.removeAll(where: members.contains)
        }
        // A connection the reader made says more than a shared word.
        for index in left {
            let near = notes.connected(to: items[index].note).map { $0.fingerprint + $0.id }
            guard let home = ideas.firstIndex(where: { idea in idea.members.contains { near.contains(items[$0].note.fingerprint + items[$0].note.id) } }) else { continue }
            ideas[home].members.append(index)
            left.removeAll { $0 == index }
        }
        // Two subjects can end up with the same name.
        var groups: [NoteIdea] = []
        for idea in ideas {
            let found = idea.members.sorted().map { items[$0].note }
            if let same = groups.firstIndex(where: { $0.name == idea.name }) { groups[same].notes += found } else { groups.append(NoteIdea(name: idea.name, notes: found)) }
        }
        groups.sort { ($1.books, $1.notes.count, $0.name) < ($0.books, $0.notes.count, $1.name) }
        return left.isEmpty ? groups : groups + [NoteIdea(name: rest, notes: left.map { items[$0].note })]
    }

    /// The word that ties the most notes together, best of all across books.
    private static func subject(of items: [Item]) -> String? {
        var found: [String: (total: Double, notes: Int, books: Set<String>)] = [:]
        for item in items {
            for (stem, strength) in item.strength {
                var entry = found[stem] ?? (0, 0, [])
                entry.total += strength
                entry.notes += 1
                entry.books.insert(item.note.fingerprint)
                found[stem] = entry
            }
        }
        func score(_ entry: (total: Double, notes: Int, books: Set<String>)) -> Double {
            // A word in nearly every note names the shelf, not a subject.
            let share = items.count > 5 ? Double(entry.notes) / Double(items.count) : 0
            return entry.total * (1 + 0.5 * Double(entry.books.count - 1)) * (share > 0.6 ? 0.4 : 1)
        }
        return found.filter { $0.value.notes > 1 && $0.value.total >= 2 }
            .max { (score($0.value), $1.key) < (score($1.value), $0.key) }?.key
    }

    private static func item(_ note: EarlierNote) -> Item {
        var item = Item(note: note, strength: [:], surfaces: [:], phrases: [:])
        // The reader's own words count most. The meaning of a kept word is the dictionary's.
        let parts: [(String, Double)] = [
            (note.word ?? "", 1), (note.question ?? "", 1.5), (note.word == nil ? note.body : "", 1.5), (note.quote, note.word == nil ? 1 : 0.6),
        ]
        for (text, value) in parts {
            var before: (surface: String, stem: String)?
            for part in text.split(whereSeparator: { ".,;:!?—()“”\"\n".contains($0) }) {
                before = nil
                for word in RelatedNotes.words(in: String(part)) {
                    guard word.stem.count >= 4 else { before = nil; continue }
                    if let said = item.strength[word.stem], value < said {
                        // In the reader's words and in the passage: this is what the note is about.
                        item.strength[word.stem] = 2
                    } else {
                        item.strength[word.stem] = max(value, item.strength[word.stem] ?? 0)
                    }
                    item.surfaces[word.stem, default: []].append(word.surface.lowercased())
                    if let first = before, String(part).contains(first.surface + " " + word.surface) {
                        let phrase = (first.surface + " " + word.surface).lowercased()
                        item.phrases[first.stem, default: []].insert(phrase)
                        item.phrases[word.stem, default: []].insert(phrase)
                    }
                    before = word
                }
            }
        }
        return item
    }

    /// The form the notes use most. When they nearly all say "natural selection", that is the name.
    private static func name(_ stem: String, _ items: [Item]) -> String {
        func common(_ words: [String]) -> (word: String, count: Int)? {
            Dictionary(grouping: words, by: { $0 }).map { (word: $0.key, count: $0.value.count) }
                .max { ($0.count, $1.word.count, $1.word) < ($1.count, $0.word.count, $0.word) }
        }
        let phrase = common(items.flatMap { Array($0.phrases[stem] ?? []) })
        if let phrase, phrase.count > 1, phrase.count * 3 >= items.count * 2 { return capitalized(phrase.word) }
        return capitalized(common(items.flatMap { $0.surfaces[stem] ?? [] })?.word ?? stem)
    }

    private static func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
}

public extension Array where Element == EarlierNote {
    /// The order the passages come in the book.
    func inReadingOrder() -> [EarlierNote] {
        func key(_ note: EarlierNote) -> (Int, Int) {
            let cfi = note.position.cfi.flatMap { EPUBCFI(value: $0) }
            let anchor = note.position.cfi.flatMap { MarkdownAnchor(value: $0) }
            return (cfi?.spineIndex.map { $0 + 1 } ?? anchor.map { $0.sectionIndex + 1 } ?? note.position.page ?? .max, cfi?.startOffset ?? anchor?.startOffset ?? 0)
        }
        return map { ($0, key($0)) }.enumerated().sorted { ($0.element.1.0, $0.element.1.1, $0.offset) < ($1.element.1.0, $1.element.1.1, $1.offset) }.map(\.element.0)
    }
}
