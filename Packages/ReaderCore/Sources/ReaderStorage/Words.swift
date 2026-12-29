import Foundation
import ReaderModels

public struct WordUndo: Equatable, Sendable {
    public var word: String
    /// Nil when the word was created by the lookup that this undo removes.
    public var previous: WordEntry?

    public init(word: String, previous: WordEntry?) {
        self.word = word
        self.previous = previous
    }
}

/// Use the same lookup for the question, the answer and the return to the book.
public struct WordReviewCue: Equatable, Sendable {
    public let lookup: LookupEntry?
    public let prompt: String?
    public let answer: String
    public let meaning: String
    public let hint: String?

    public var canRecall: Bool { prompt != nil || hint != nil }

    public init(_ word: WordEntry) {
        func useful(_ text: String) -> Bool { text.rangeOfCharacter(from: .alphanumerics) != nil }
        meaning = WordStore.effectiveDefinition(for: word)
        let masked = LearningTextAnalyzer.clozePrompt(word: word.word, text: meaning) ?? meaning
        hint = useful(masked) ? masked : nil
        // A later sentence with “art” makes a clearer cue than an early “part”.
        // Preserve the literal fallback for scripts without word breaks.
        for allowEmbedded in [false, true] {
            for entry in word.lookups {
                guard let line = LearningTextAnalyzer.clozePrompt(
                    word: word.word, text: entry.sentence, allowEmbedded: allowEmbedded
                ), useful(line) else { continue }
                lookup = entry
                prompt = line
                answer = entry.sentence
                return
            }
        }
        lookup = word.lookups.first { $0.quote.localizedCaseInsensitiveContains(word.word) }
        prompt = nil
        answer = word.word
    }
}

public enum WordStore {
    public static func record(
        words: inout [WordEntry],
        word rawWord: String,
        definition: String,
        explanation: String?,
        explanationProvider: String?,
        occurrence: LookupEntry,
        id: String
    ) -> WordUndo {
        let key = normalize(rawWord)
        let previous = words.first { normalize($0.word) == key }
        let undo = WordUndo(word: key, previous: previous)
        if var existing = previous {
            if existing.definition.isEmpty, !definition.isEmpty {
                existing.definition = definition
            }
            if let explanation, !explanation.isEmpty {
                existing.explanation = explanation
                existing.explanationProvider = explanationProvider
            }
            existing.lookups.append(occurrence)
            replace(&words, existing)
        } else {
            words.append(WordEntry(
                id: id,
                word: key,
                definition: definition,
                explanation: explanation,
                explanationProvider: explanationProvider,
                lookups: [occurrence]
            ))
        }
        return undo
    }

    public static func undo(words: inout [WordEntry], _ undo: WordUndo) {
        let key = normalize(undo.word)
        if let previous = undo.previous {
            replace(&words, previous)
        } else {
            words.removeAll { normalize($0.word) == key }
        }
    }

    public static func setLearned(words: inout [WordEntry], id: String, learned: Bool) {
        guard let index = words.firstIndex(where: { $0.id == id }) else { return }
        words[index].learned = learned
    }

    /// Matches modern Unicode Z* + U+0009..U+000D + U+0085 (excluding legacy U+200B),
    /// keeping Swift, Mobile TypeScript, and TailDrive Rust wordId normalization identical.
    private static let trimCharacterSet = CharacterSet.whitespacesAndNewlines
        .subtracting(CharacterSet(charactersIn: "\u{200B}"))

    public static func normalize(_ word: String) -> String {
        word.trimmingCharacters(in: trimCharacterSet).lowercased()
    }

    /// Best available definition text for display or export, falling back to the AI
    /// plain-language explanation when `definition` is blank or an old placeholder.
    public static func effectiveDefinition(for word: WordEntry) -> String {
        let trimmed = word.definition.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != "No dictionary entry." {
            return trimmed
        }
        return word.explanation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Maps Obsidian vault vocabulary entries into `WordEntry` rows for the session.
    public static func fromVault(_ entries: [VocabEntry]) -> [WordEntry] {
        entries.map { entry in
            WordEntry(
                id: entry.readerOwned ? entry.id : "hand_\(entry.word.lowercased())",
                word: entry.word,
                definition: entry.meaning,
                explanation: entry.plainLanguage,
                lookups: [LookupEntry(
                    id: "l_\(entry.id)",
                    page: entry.page,
                    section: entry.chapter.map { "Chapter \($0)" },
                    quote: entry.word,
                    sentence: entry.bookContext,
                    date: entry.added
                )]
            )
        }
    }

    private static func replace(_ words: inout [WordEntry], _ entry: WordEntry) {
        if let index = words.firstIndex(where: { normalize($0.word) == normalize(entry.word) }) {
            words[index] = entry
        } else {
            words.append(entry)
        }
    }
}

public struct ExportBook: Equatable, Sendable {
    public var title: String
    public var words: [WordEntry]

    public init(title: String, words: [WordEntry]) {
        self.title = title
        self.words = words
    }
}

public enum WordExport {
    public static func markdown(books: [ExportBook], date: String) -> String {
        let merged = merge(books)
        let bookCount = books.count
        let noun = bookCount == 1 ? "book" : "books"
        var out = "# All words · exported \(date) from \(bookCount) \(noun)\n"
        for item in merged {
            out += "\n## \(item.word)\n"
            if !item.definition.isEmpty {
                out += item.definition + "\n"
            }
            for sighting in item.sightings {
                out += "- \(sighting.book) · \(sighting.location) · \"\(sighting.sentence)\"\n"
            }
        }
        return out
    }

    public static func csv(books: [ExportBook]) -> String {
        var rows = ["word,definition,learned,book,location,section,sentence,date"]
        for item in merge(books) {
            for sighting in item.sightings {
                let fields = [
                    item.word,
                    item.definition,
                    item.learned ? "true" : "false",
                    sighting.book,
                    sighting.location,
                    sighting.section,
                    sighting.sentence,
                    sighting.date,
                ].map(csvEscape)
                rows.append(fields.joined(separator: ","))
            }
        }
        return rows.joined(separator: "\n") + "\n"
    }

    private struct Sighting {
        var book: String
        var location: String
        var section: String
        var sentence: String
        var date: String
        var page: Int
    }

    private struct Merged {
        var word: String
        var definition: String
        var learned: Bool
        var sightings: [Sighting]
    }

    private static func merge(_ books: [ExportBook]) -> [Merged] {
        var order: [String] = []
        var byWord: [String: Merged] = [:]
        for book in books {
            for entry in book.words {
                let key = WordStore.normalize(entry.word)
                if byWord[key] == nil {
                    order.append(key)
                    byWord[key] = Merged(word: key, definition: "", learned: false, sightings: [])
                }
                if byWord[key]?.definition.isEmpty == true, !entry.definition.isEmpty {
                    byWord[key]?.definition = entry.definition
                }
                if entry.learned { byWord[key]?.learned = true }
                let sightings = entry.lookups.isEmpty
                    ? [Sighting(book: book.title, location: "—", section: "", sentence: "", date: "", page: Int.max)]
                    : entry.lookups.map { lookup in
                        Sighting(
                            book: book.title,
                            location: lookup.page.map { "p. \($0)" } ?? (lookup.cfi ?? "—"),
                            section: lookup.section ?? "",
                            sentence: emphasize(lookup),
                            date: lookup.date,
                            page: lookup.page ?? Int.max
                        )
                    }
                byWord[key]?.sightings.append(contentsOf: sightings)
            }
        }
        return order.sorted().compactMap { key in
            guard var item = byWord[key] else { return nil }
            item.sightings.sort { lhs, rhs in
                if lhs.book != rhs.book { return lhs.book < rhs.book }
                return lhs.page < rhs.page
            }
            return item
        }
    }

    private static func emphasize(_ lookup: LookupEntry) -> String {
        let sentence = lookup.sentence.isEmpty
            ? lookup.prefix + lookup.quote + lookup.suffix
            : lookup.sentence
        guard !lookup.quote.isEmpty, let range = sentence.range(of: lookup.quote) else { return sentence }
        if sentence.contains("**\(lookup.quote)**") { return sentence }
        return sentence.replacingCharacters(in: range, with: "**\(lookup.quote)**")
    }

    private static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}

public enum SentenceSpan {
    public static func sentence(
        containing quote: String, in text: String, atUTF16Offset offset: Int? = nil
    ) -> (sentence: String, prefix: String, suffix: String)? {
        guard !quote.isEmpty, let first = text.range(of: quote) else { return nil }
        var range = first
        if let offset, offset >= 0, offset < text.utf16.count,
           let index = Range(NSRange(location: offset, length: 0), in: text)?.lowerBound {
            // PDFKit can include leading white space in a selection.
            let position = text[index...].drop(while: \.isWhitespace).startIndex
            range = text.range(of: quote, options: .anchored, range: position..<text.endIndex) ?? first
        }
        let start = boundaryStart(text, before: range.lowerBound)
        let endsSentence = quote.last.map { ".?!".contains($0) } ?? false
        let end = endsSentence ? range.upperBound : boundaryEnd(text, after: range.upperBound)
        let sentence = String(text[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        // A repeated sentence can be distinguished only by words outside it.
        let repeated = range != first || text[range.upperBound...].contains(quote)
        let before = repeated ? text.startIndex : start
        let after = repeated ? text.endIndex : end
        let prefix = String(text[before..<range.lowerBound].suffix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = String(text[range.upperBound..<after].prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        return (sentence, prefix, suffix)
    }

    private static func boundaryStart(_ text: String, before index: String.Index) -> String.Index {
        var cursor = index
        while cursor > text.startIndex {
            let previous = text.index(before: cursor)
            let character = text[previous]
            if character == "\n" || character == "." || character == "?" || character == "!" {
                return cursor
            }
            cursor = previous
        }
        return text.startIndex
    }

    private static func boundaryEnd(_ text: String, after index: String.Index) -> String.Index {
        var cursor = index
        while cursor < text.endIndex {
            let character = text[cursor]
            cursor = text.index(after: cursor)
            if character == "\n" || character == "." || character == "?" || character == "!" {
                return cursor
            }
        }
        return text.endIndex
    }
}
